package waypost.common.push;

import com.google.gson.JsonElement;
import com.google.gson.JsonParser;
import java.io.Closeable;
import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CancellationException;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.Event;
import waypost.common.GameBridge;
import waypost.common.auth.DeviceStore;
import waypost.common.auth.RateLimiter;
import waypost.common.store.Skins;

/**
 * Sends the notifications on threads of its own, so that a slow Bark server holds up neither the
 * game nor the storing of events. A device has one notification on the way at a time, the oldest it
 * has waiting, so that they arrive in their order and the other threads are left to other devices.
 */
public final class Pusher implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int THREADS = 4;
    private static final int CAPACITY = 200;
    private static final int PER_DEVICE = 20;
    /** So that the phones of one player cannot keep every thread. */
    private static final int THREADS_PER_PLAYER = 2;
    private static final int TIMEOUTS_BEFORE_PAUSE = 3;
    /** How often a device may go ahead of one that waits, before that one gets a turn. */
    private static final int PASSES = 10;
    private static final Duration PAUSE = Duration.ofMinutes(1);
    private static final int PER_MINUTE = 30;
    private static final int TESTS = 2;
    private static final Duration TEST_WAIT = Duration.ofSeconds(8);
    private static final Duration CLOSE_WAIT = Duration.ofSeconds(2);
    private static final List<Duration> RETRIES =
            List.of(Duration.ofSeconds(5), Duration.ofSeconds(30));

    public enum TestResult {
        SENT,
        /** As many tests as may wait are waiting. */
        BUSY,
        FAILED
    }

    /** How a message reaches Bark, which tests replace. */
    interface Transport {
        BarkClient.Result send(String address, Map<String, String> fields);
    }

    /**
     * @param due in {@link System#nanoTime}, later than now for another try
     * @param failedAt the address whose failure it waits after, or null
     * @param arrival the place in the order of the events, which another try keeps
     */
    private record Job(String device, UUID player, PushRules.Notification notification, int tries,
            long due, long arrival, String failedAt) {}

    /** What is known of the Bark of a device, in the order in which due ones are taken. */
    private enum Speed {
        ANSWERS,
        UNTRIED,
        /** The last answer did not come in time. */
        SLOW
    }

    private static final class Turn {
        /** When it was last sent to, counted in sends. 0 if never. */
        long served;
        /** The address of the last answer, which the rest is about. Null before the first. */
        String url;
        Speed speed = Speed.UNTRIED;
        int timeouts;
        boolean paused;
        long pausedUntil;

        void forget() {
            url = null;
            speed = Speed.UNTRIED;
            timeouts = 0;
            paused = false;
        }
    }

    private final PushStore store;
    private final GameBridge game;
    private final Skins skins;
    private final UUID serverId;
    private final Transport transport;
    private final List<Duration> retries;
    private final Duration pause;
    /** One thread is left to devices that are not known to be slow. */
    private final int slowThreads;
    private final PushRules rules;
    private final RateLimiter rate;
    /** Guards itself and the fields down to {@link #closed}. */
    private final List<Job> queue = new ArrayList<>();
    /** The devices being sent to which were slow when they were taken. */
    private final Set<String> slow = new HashSet<>();
    private final Set<String> busy = new HashSet<>();
    private final Map<UUID, Integer> sending = new HashMap<>();
    private final Map<String, Turn> turns = new HashMap<>();
    private long served;
    private int passes;
    /** Which end of the devices never sent to is next. */
    private boolean oldestNext;
    private final AtomicLong arrivals = new AtomicLong();
    private boolean closed;
    private final List<Thread> senders = new ArrayList<>();
    private final Semaphore testing = new Semaphore(TESTS);
    private final ThreadPoolExecutor testers;
    private final Set<Future<?>> waitingTests = ConcurrentHashMap.newKeySet();
    private volatile boolean testsStopped;

    public Pusher(PushStore store, DeviceStore devices, GameBridge game, Skins skins,
            UUID serverId, Clock clock, BarkClient bark) {
        this(store, devices, game, skins, serverId, clock, bark, RETRIES, PAUSE, THREADS);
    }

    Pusher(PushStore store, DeviceStore devices, GameBridge game, Skins skins, UUID serverId,
            Clock clock, Transport transport, List<Duration> retries, Duration pause, int threads) {
        this.store = store;
        this.game = game;
        this.skins = skins;
        this.serverId = serverId;
        this.transport = transport;
        this.retries = retries;
        this.pause = pause;
        this.slowThreads = Math.max(1, threads - 1);
        this.rules = new PushRules(store, devices, game, serverId, clock);
        this.rate = new RateLimiter(PER_MINUTE, Duration.ofMinutes(1), clock);
        devices.onRevoke(device -> store.remove(device.id()));
        store.onPut(this::forgetAnOldAddress);
        // Devices that are gone without that, such as with a broken file of devices.
        for (PushStore.Settings settings : store.all()) {
            if (devices.list(settings.player()).stream()
                    .noneMatch(d -> d.id().equals(settings.device()))) {
                store.remove(settings.device());
            }
        }
        this.testers = new ThreadPoolExecutor(TESTS, TESTS, 30, TimeUnit.SECONDS,
                new LinkedBlockingQueue<>(), task -> daemon(task, "waypost-push-test"));
        testers.allowCoreThreadTimeOut(true);
        for (int i = 0; i < threads; i++) {
            Thread sender = daemon(this::run, "waypost-push");
            senders.add(sender);
            sender.start();
        }
    }

    private static Thread daemon(Runnable task, String name) {
        Thread thread = new Thread(task, name);
        thread.setDaemon(true);
        return thread;
    }

    public PushStore store() {
        return store;
    }

    /** Takes a stored event. Does not wait for the network. */
    public void offer(Event event) {
        for (PushRules.Delivery delivery : rules.apply(event)) {
            if (rate.tryAcquire(delivery.device())) {
                store.get(delivery.device()).ifPresent(settings -> add(new Job(delivery.device(),
                        settings.player(), delivery.notification(), 0, System.nanoTime(),
                        arrivals.getAndIncrement(), null)));
            }
        }
    }

    /** Sends one notification and waits for the answer. */
    public TestResult test(String address, String language) {
        if (!testing.tryAcquire()) {
            return TestResult.BUSY;
        }
        Map<String, String> fields = fields(game.serverName(),
                language.equals("zh-Hant") ? "通知設定好了" : "Notifications work", null,
                "waypost://feed?s=" + serverId);
        Future<BarkClient.Result> sent;
        try {
            sent = testers.submit(() -> {
                try {
                    return transport.send(address, fields);
                } finally {
                    testing.release();
                }
            });
        } catch (RejectedExecutionException closing) {
            testing.release();
            return TestResult.FAILED;
        }
        waitingTests.add(sent);
        // Stopped while it was being handed over.
        if (testsStopped) {
            sent.cancel(true);
        }
        try {
            // Looking up a name has no time limit of its own.
            return sent.get(TEST_WAIT.toMillis(), TimeUnit.MILLISECONDS) == BarkClient.Result.SENT
                    ? TestResult.SENT : TestResult.FAILED;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return TestResult.FAILED;
        } catch (ExecutionException | TimeoutException | CancellationException e) {
            return TestResult.FAILED;
        } finally {
            waitingTests.remove(sent);
        }
    }

    /**
     * Answers the tests that are waiting, so that closing the HTTP server does not wait for them.
     * No test is sent after this.
     */
    public void stopTests() {
        testsStopped = true;
        // Before their threads are interrupted, which could end one with an answer.
        waitingTests.forEach(test -> test.cancel(true));
        testers.shutdownNow();
    }

    private Map<String, String> fields(String title, String body, UUID about, String link) {
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("title", title);
        fields.put("body", body);
        fields.put("group", game.serverName());
        if (about != null) {
            JsonElement skin = JsonParser.parseString(skins.listing().json())
                    .getAsJsonObject().getAsJsonObject("skins").get(about.toString());
            if (skin != null) {
                fields.put("icon",
                        "https://mc-heads.net/avatar/" + skin.getAsString() + "/180");
            }
        }
        fields.put("url", link);
        return fields;
    }

    private void add(Job job) {
        synchronized (queue) {
            if (closed) {
                return;
            }
            if (!makeRoom(job)) {
                return;
            }
            // In the order of arrival, so another try goes back ahead of what came later.
            int at = queue.size();
            while (at > 0 && queue.get(at - 1).arrival() > job.arrival()) {
                at--;
            }
            queue.add(at, job);
            queue.notifyAll();
        }
    }

    /**
     * A device only pushes out its own notifications, and private messages last. When the whole
     * queue is full, the device with the most waiting loses one, so that a few devices cannot push
     * out the others.
     *
     * @return false if the new one is the one to drop
     */
    private boolean makeRoom(Job job) {
        Map<String, Integer> held = new HashMap<>();
        queue.forEach(waiting -> held.merge(waiting.device(), 1, Integer::sum));
        int mine = held.merge(job.device(), 1, Integer::sum);
        boolean ownFull = mine > PER_DEVICE;
        if (!ownFull && queue.size() < CAPACITY) {
            return true;
        }
        LOG.warn("Too many notifications are waiting, one is dropped");
        Job other = null;
        Job secret = null;
        for (Job waiting : queue) {
            if (ownFull && !waiting.device().equals(job.device())) {
                continue;
            }
            int count = held.get(waiting.device());
            if (!waiting.notification().isPrivate()) {
                if (other == null || count > held.get(other.device())) {
                    other = waiting;
                }
            } else if (secret == null || count > held.get(secret.device())) {
                secret = waiting;
            }
        }
        if (!job.notification().isPrivate()) {
            if (other == null || mine > held.get(other.device())) {
                return false;
            }
            queue.remove(other);
        } else {
            queue.remove(other != null ? other : secret);
        }
        return true;
    }

    /**
     * The next one that is due, of the device whose turn it is. Null when there is nothing more to
     * do.
     */
    private Job take() {
        synchronized (queue) {
            while (true) {
                long now = System.nanoTime();
                long wait = Long.MAX_VALUE;
                List<Job> ready = new ArrayList<>();
                Set<String> seen = new HashSet<>();
                for (Job job : queue) {
                    // Only the oldest of a device, even while that one waits for another try.
                    if (!seen.add(job.device()) || busy.contains(job.device())
                            || sending.getOrDefault(job.player(), 0) >= THREADS_PER_PLAYER) {
                        continue;
                    }
                    Turn turn = turn(job.device());
                    if (turn.speed == Speed.SLOW && slow.size() >= slowThreads) {
                        continue;
                    }
                    long left = delay(job, now);
                    if (left > 0) {
                        wait = Math.min(wait, left);
                    } else {
                        ready.add(job);
                    }
                }
                if (!ready.isEmpty()) {
                    Job next = choose(ready);
                    // Not remove(next), which would take an equal one that is older.
                    queue.remove(indexOf(next));
                    busy.add(next.device());
                    sending.merge(next.player(), 1, Integer::sum);
                    Turn turn = turn(next.device());
                    turn.served = ++served;
                    if (turn.speed == Speed.SLOW) {
                        slow.add(next.device());
                    }
                    return next;
                }
                if (closed && queue.isEmpty()) {
                    return null;
                }
                try {
                    if (wait == Long.MAX_VALUE) {
                        queue.wait();
                    } else {
                        TimeUnit.NANOSECONDS.timedWait(queue, wait);
                    }
                } catch (InterruptedException e) {
                    // Only close() ends these threads.
                }
            }
        }
    }

    /**
     * A device that answers goes before one never tried, and that one before a slow one. Among
     * equals, the one not sent to for the longest time. Now and then the one that was passed over
     * for the longest time goes instead, or it could wait forever.
     */
    private Job choose(List<Job> ready) {
        // Only devices never sent to are equal in both. Nobody knows which of them are slow, so
        // the newest and the oldest take turns: a new message does not wait for every one before
        // it, nor a waiting one for every one after it. One with many on both sides still waits.
        boolean oldest = oldestNext;
        Job best = Collections.min(ready, Comparator
                .comparing((Job job) -> turn(job.device()).speed)
                .thenComparingLong(job -> turn(job.device()).served)
                .thenComparingLong(job -> oldest ? job.arrival() : -job.arrival()));
        Speed speed = turn(best.device()).speed;
        Optional<Job> passedOver = ready.stream()
                .filter(job -> turn(job.device()).speed.compareTo(speed) > 0)
                .min(Comparator.comparingLong((Job job) -> turn(job.device()).served)
                        .thenComparingLong(Job::arrival));
        if (passedOver.isPresent() && ++passes > PASSES) {
            passes = 0;
            return passedOver.get();
        }
        if (turn(best.device()).served == 0) {
            oldestNext = !oldestNext;
        }
        return best;
    }

    /** How long until it may be sent. */
    private long delay(Job job, long now) {
        // The wait after a failure of one address says nothing about another one.
        long left = job.failedAt() == null || hasAddress(job.device(), job.failedAt())
                ? job.due() - now : 0;
        Turn turn = turn(job.device());
        return turn.paused ? Math.max(left, turn.pausedUntil - now) : left;
    }

    private int indexOf(Job job) {
        for (int i = 0; ; i++) {
            if (queue.get(i) == job) {
                return i;
            }
        }
    }

    private Turn turn(String device) {
        return turns.computeIfAbsent(device, id -> new Turn());
    }

    /** A device whose Bark keeps timing out rests, and its notifications wait. */
    private void record(String device, String url, BarkClient.Result result) {
        synchronized (queue) {
            // The address was changed while this was on the way.
            if (!hasAddress(device, url)) {
                return;
            }
            Turn turn = turn(device);
            turn.url = url;
            if (result != BarkClient.Result.TIMED_OUT) {
                turn.speed = Speed.ANSWERS;
                turn.timeouts = 0;
                return;
            }
            turn.speed = Speed.SLOW;
            if (++turn.timeouts >= TIMEOUTS_BEFORE_PAUSE) {
                turn.timeouts = 0;
                turn.paused = true;
                turn.pausedUntil = System.nanoTime() + pause.toNanos();
            }
        }
    }

    /** What was found out about an address says nothing about another one. */
    private void forgetAnOldAddress(String device) {
        synchronized (queue) {
            Turn turn = turns.get(device);
            if (turn != null && turn.url != null && !hasAddress(device, turn.url)) {
                turn.forget();
                queue.notifyAll();
            }
        }
    }

    private boolean hasAddress(String device, String url) {
        return store.get(device).map(settings -> settings.url().equals(url)).orElse(false);
    }

    private void run() {
        for (Job job = take(); job != null; job = take()) {
            try {
                send(job);
            } catch (Throwable e) {
                // Errors too, or this thread would be lost. Without the message of the exception,
                // which could quote a private message or the address.
                LOG.error("Cannot send a notification: {}", e.getClass().getName());
            } finally {
                synchronized (queue) {
                    busy.remove(job.device());
                    slow.remove(job.device());
                    sending.merge(job.player(), -1, (held, less) -> held + less == 0
                            ? null : held + less);
                    queue.notifyAll();
                }
            }
        }
    }

    private void send(Job job) {
        PushStore.Settings settings = store.get(job.device()).orElse(null);
        if (settings == null || !rules.mayReceive(settings)) {
            return;
        }
        PushRules.Notification notification = job.notification();
        BarkClient.Result result = transport.send(settings.url(), fields(notification.title(),
                notification.body(), notification.about(), notification.link()));
        record(job.device(), settings.url(), result);
        switch (result) {
            case KEY_GONE -> {
                LOG.info("Bark no longer knows the key of device {}", job.device());
                store.markFailed(job.device(), settings.url());
            }
            case UNREACHABLE, TIMED_OUT -> {
                if (job.tries() < retries.size()) {
                    add(new Job(job.device(), job.player(), notification, job.tries() + 1,
                            System.nanoTime() + retries.get(job.tries()).toNanos(), job.arrival(),
                            settings.url()));
                } else {
                    LOG.debug("Gave up a notification for device {}", job.device());
                }
            }
            case REFUSED -> LOG.debug("Bark refused a notification for device {}", job.device());
            case SENT -> { }
        }
    }

    /** Sends what is waiting for a moment, then drops the rest so the game server can stop. */
    @Override
    public void close() {
        synchronized (queue) {
            if (closed) {
                return;
            }
            closed = true;
            long now = System.nanoTime();
            queue.removeIf(job -> delay(job, now) > 0);
            queue.notifyAll();
        }
        stopTests();
        long end = System.nanoTime() + CLOSE_WAIT.toNanos();
        try {
            for (Thread sender : senders) {
                long left = TimeUnit.NANOSECONDS.toMillis(end - System.nanoTime());
                if (left > 0) {
                    sender.join(left);
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        synchronized (queue) {
            if (!queue.isEmpty()) {
                LOG.warn("Stopped before {} notifications were sent", queue.size());
                queue.clear();
            }
            queue.notifyAll();
        }
    }
}
