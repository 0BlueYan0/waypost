package waypost.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;
import java.util.function.Function;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;
import waypost.common.push.BarkClient.Result;
import waypost.common.store.Skins;

class PusherTest {
    @TempDir
    Path dir;

    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");

    private record Sent(String url, Map<String, String> fields) {
        String text() {
            return fields.get("body");
        }
    }

    private Phones phones;
    private Skins skins;
    private Pusher pusher;
    private final List<Sent> sent = new CopyOnWriteArrayList<>();
    private volatile Result answer = Result.SENT;
    /** Sending waits here while it is set. */
    private volatile CountDownLatch hold;

    /** Sends for which this gives permits wait for one each. */
    private volatile Function<String, Semaphore> gate = url -> null;
    /** Given out at the end as well, or a thread would be left for the tests of the server. */
    private final Semaphore answers = new Semaphore(0, true);
    /** As many of the next sends time out. */
    private final AtomicInteger failNext = new AtomicInteger();
    private List<Duration> retries = List.of(Duration.ofMillis(50), Duration.ofMillis(100));
    private Duration pause = Duration.ofMillis(100);

    @BeforeEach
    void start() throws IOException {
        phones = new Phones(dir);
        skins = Skins.open(dir.resolve("skins.json"));
    }

    @AfterEach
    void stop() {
        answers.release(1000);
        if (hold != null) {
            hold.countDown();
        }
        if (pusher != null) {
            pusher.close();
        }
        skins.close();
    }

    private Pusher pusher(int threads) {
        pusher = new Pusher(phones.store, phones.devices, phones.game, skins, UUID.randomUUID(),
                phones.clock, (url, fields) -> {
                    sent.add(new Sent(url, fields));
                    Semaphore permits = gate.apply(url);
                    if (permits != null) {
                        permits.acquireUninterruptibly();
                    }
                    CountDownLatch wait = hold;
                    if (wait != null) {
                        try {
                            wait.await(30, TimeUnit.SECONDS);
                        } catch (InterruptedException e) {
                            Thread.currentThread().interrupt();
                        }
                    }
                    if (failNext.getAndDecrement() > 0 || url.contains("/hang")) {
                        return Result.TIMED_OUT;
                    }
                    return url.endsWith("/broken") ? Result.UNREACHABLE : answer;
                }, retries, pause, threads);
        return pusher;
    }

    private String phone(PlayerRef player, String key) {
        String device = phones.pair(player);
        phones.settings(device, new PushStore.Settings(device, player.uuid(),
                "https://bark.example/" + key, "en", true, true, false, true, false, false, List.of(),
                false));
        return device;
    }

    private static Event chat(String text) {
        return new Event(1, 1, EventType.CHAT, ALEX, null, "sam " + text, null, null, "game");
    }

    private static Event msg(String text) {
        return new Event(1, 1, EventType.MSG, ALEX, SAM, text, null, null, "game");
    }

    private static void await(BooleanSupplier condition) throws InterruptedException {
        long end = System.nanoTime() + Duration.ofSeconds(10).toNanos();
        while (!condition.getAsBoolean()) {
            assertTrue(System.nanoTime() < end, "timed out");
            Thread.sleep(10);
        }
    }

    @Test
    void sendsTheFieldsOfBark() throws Exception {
        phone(SAM, "key001");
        pusher(1).offer(msg("psst"));
        await(() -> sent.size() == 1);
        Map<String, String> fields = sent.get(0).fields();
        assertEquals("https://bark.example/key001", sent.get(0).url());
        assertEquals("Alex", fields.get("title"));
        assertEquals("psst", fields.get("body"));
        assertEquals("Example Server", fields.get("group"));
        assertTrue(fields.get("url").startsWith("waypost://chat?s="));
        assertFalse(fields.containsKey("icon"), "no skin");
    }

    @Test
    void theIconIsTheHeadOfTheirSkin() throws Exception {
        phone(SAM, "key001");
        String textures = new String(
                getClass().getResourceAsStream("/textures-1.txt").readAllBytes()).trim();
        skins.see(Map.of(ALEX.uuid(), textures));
        await(() -> !skins.listing().json().equals("{\"skins\":{}}"));
        pusher(1).offer(msg("psst"));
        await(() -> sent.size() == 1);
        assertEquals("https://mc-heads.net/avatar/" + Skins.hash(textures).orElseThrow() + "/180",
                sent.get(0).fields().get("icon"));
    }

    @Test
    void anUnreachableServerIsTriedTwiceMore() throws Exception {
        phone(SAM, "broken");
        pusher(1).offer(msg("psst"));
        await(() -> sent.size() == 3);
        Thread.sleep(400);
        assertEquals(3, sent.size());
    }

    @Test
    void aRefusedMessageIsNotSentAgain() throws Exception {
        phone(SAM, "key001");
        answer = Result.REFUSED;
        pusher(1).offer(msg("psst"));
        await(() -> sent.size() == 1);
        Thread.sleep(400);
        assertEquals(1, sent.size());
    }

    @Test
    void aGoneKeyStopsAndIsMarked() throws Exception {
        String device = phone(SAM, "key001");
        answer = Result.KEY_GONE;
        Pusher pusher = pusher(1);
        pusher.offer(msg("one"));
        await(() -> phones.store.get(device).orElseThrow().failed());
        pusher.offer(msg("two"));
        Thread.sleep(300);
        assertEquals(1, sent.size());
    }

    @Test
    void oneFailingDeviceDoesNotStopAnother() throws Exception {
        phone(SAM, "broken");
        phone(SAM, "key002");
        pusher(1).offer(msg("psst"));
        await(() -> sent.stream().anyMatch(s -> s.url().endsWith("key002")));
    }

    @Test
    void retriesStopWhenTheDeviceIsGone() throws Exception {
        String device = phone(SAM, "broken");
        hold = new CountDownLatch(1);
        pusher(1).offer(msg("psst"));
        await(() -> sent.size() == 1);
        phones.devices.revoke(SAM.uuid(), device);
        hold.countDown();
        Thread.sleep(400);
        assertEquals(1, sent.size());
    }

    @Test
    void thirtyNotificationsAMinuteForEachDevice() throws Exception {
        phone(SAM, "key001");
        phone(SAM, "key002");
        Pusher pusher = pusher(1);
        // One at a time, or the limit of the queue would apply as well.
        for (int i = 0; i < 40; i++) {
            pusher.offer(msg("m" + i));
            int expected = 2 * Math.min(i + 1, 30);
            await(() -> sent.size() == expected);
        }
        Thread.sleep(200);
        assertEquals(60, sent.size());
        phones.clock.advance(Duration.ofMinutes(1));
        pusher.offer(msg("later"));
        await(() -> sent.size() == 62);
    }

    @Test
    void aFullQueueDropsTheOldestAndPrivateMessagesLast() throws Exception {
        // Enough devices that the limit of one of them does not apply.
        for (int i = 0; i < 12; i++) {
            phone(SAM, "key1" + (10 + i));
        }
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        pusher.offer(chat("first"));
        await(() -> sent.size() == 1);
        // 11 of the first are still waiting, then 12 private ones and 216 chats.
        pusher.offer(msg("secret"));
        for (int i = 0; i < 18; i++) {
            pusher.offer(chat("c" + i));
        }
        hold.countDown();
        await(() -> sent.size() == 201);
        Thread.sleep(200);
        assertEquals(201, sent.size(), "200 waiting and the one already being sent");
        List<String> texts = new ArrayList<>(sent.stream().map(Sent::text).toList());
        assertEquals(12, texts.stream().filter("secret"::equals).count());
        assertEquals(1, texts.stream().filter("sam first"::equals).count());
        assertEquals(12, texts.stream().filter("sam c17"::equals).count());
    }

    private void onlyPrivate(String device, PlayerRef player, String key) {
        phones.settings(device, new PushStore.Settings(device, player.uuid(),
                "https://bark.example/" + key, "en", true, false, false, false, false, false, List.of(),
                false));
    }

    private static Event death(int number) {
        return new Event(1, 1, EventType.DEATH, ALEX, null, "d" + number, null, null, null);
    }

    private boolean arrived(String text) {
        return sent.stream().anyMatch(s -> s.text().equals(text));
    }

    /** Four phones whose Bark never answers in time, with six notifications each. */
    @Test
    void slowPhonesDoNotMakeAnotherWaitForAllOfThem() throws Exception {
        for (int i = 1; i <= 4; i++) {
            phone(new PlayerRef(UUID.randomUUID(), "Slow" + i), "slow0" + i);
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        gate = url -> url.contains("/slow") ? answers : null;
        answer = Result.TIMED_OUT;
        Pusher pusher = pusher(4);
        for (int i = 0; i < 6; i++) {
            pusher.offer(death(i));
        }
        await(() -> sent.size() == 4);
        pusher.offer(msg("psst"));
        // One of the four times out.
        answers.release();
        await(() -> arrived("psst"));
    }

    @Test
    void thePhonesOfOnePlayerDoNotTakeEveryThread() throws Exception {
        PlayerRef kim = new PlayerRef(UUID.randomUUID(), "Kim");
        for (int i = 1; i <= 4; i++) {
            phone(kim, "slow0" + i);
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        gate = url -> url.contains("/slow") ? answers : null;
        Pusher pusher = pusher(4);
        pusher.offer(death(0));
        await(() -> sent.size() >= 2);
        pusher.offer(msg("psst"));
        await(() -> arrived("psst"));
        answers.release(4);
    }

    @Test
    void aDeviceThatTimesOutThreeTimesRestsForAWhile() throws Exception {
        phone(SAM, "key001");
        answer = Result.TIMED_OUT;
        retries = List.of();
        pause = Duration.ofMillis(800);
        Pusher pusher = pusher(1);
        long start = System.nanoTime();
        for (int i = 0; i < 4; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> sent.size() == 3);
        Thread.sleep(200);
        assertEquals(3, sent.size());
        // Still waiting, not dropped.
        await(() -> sent.size() == 4);
        assertTrue(Duration.ofNanos(System.nanoTime() - start).toMillis() >= 800);
    }

    @Test
    void failuresThatComeAtOnceDoNotRestADevice() throws Exception {
        phone(SAM, "broken");
        retries = List.of();
        pause = Duration.ofMinutes(1);
        Pusher pusher = pusher(1);
        for (int i = 0; i < 5; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> sent.size() == 5);
    }

    @Test
    void aDeviceKeepsTwentyAndDropsItsOwnPrivateMessagesLast() throws Exception {
        phone(SAM, "key001");
        phone(SAM, "key002");
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        pusher.offer(msg("first"));
        await(() -> sent.size() == 1);
        for (int i = 0; i < 10; i++) {
            pusher.offer(chat("c" + i));
        }
        for (int i = 0; i < 15; i++) {
            pusher.offer(msg("p" + i));
        }
        hold.countDown();
        // 20 of each and the one already on the way, whose other copy was still waiting.
        await(() -> sent.size() == 41);
        Thread.sleep(200);
        assertEquals(41, sent.size());
        assertEquals(2, sent.stream().filter(s -> s.text().equals("p0")).count());
        assertEquals(2, sent.stream().filter(s -> s.text().equals("sam c9")).count());
        assertFalse(arrived("sam c0"), "the oldest that is not private goes first");
    }

    @Test
    void aFewDevicesWithAFullQueueDoNotPushOutOthers() throws Exception {
        PlayerRef kim = new PlayerRef(UUID.randomUUID(), "Kim");
        PlayerRef pat = new PlayerRef(UUID.randomUUID(), "Pat");
        for (int i = 0; i < 11; i++) {
            onlyPrivate(phones.pair(kim), kim, "hog1" + (10 + i));
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        onlyPrivate(phones.pair(pat), pat, "busy01");
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        // Keeps the only thread, so that the message of Sam stays in the queue as it fills up.
        pusher.offer(new Event(1, 1, EventType.MSG, ALEX, pat, "first", null, null, "game"));
        await(() -> sent.size() == 1);
        pusher.offer(msg("mine"));
        Event toKim = new Event(1, 1, EventType.MSG, ALEX, kim, "hog", null, null, "game");
        for (int i = 0; i < 20; i++) {
            pusher.offer(toKim);
        }
        hold.countDown();
        await(() -> arrived("mine"));
    }

    private long toHanging() {
        return sent.stream().filter(s -> s.url().contains("/hang")).count();
    }

    /**
     * Slow phones with six notifications each take every thread while nobody knows that they are
     * slow. The private message of somebody else then goes out after one of them timed out.
     */
    private void notHeldUpBy(int players, int phonesEach, boolean heardBefore) throws Exception {
        for (int i = 0; i < players; i++) {
            PlayerRef slow = new PlayerRef(UUID.randomUUID(), "Slow" + i);
            for (int j = 0; j < phonesEach; j++) {
                phone(slow, "hang" + i + "-" + j);
            }
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        gate = url -> url.contains("/hang") ? answers : null;
        retries = List.of();
        Pusher pusher = pusher(4);
        if (heardBefore) {
            pusher.offer(msg("earlier"));
            await(() -> arrived("earlier"));
        }
        for (int i = 0; i < 6; i++) {
            pusher.offer(death(i));
        }
        await(() -> toHanging() == 4);
        pusher.offer(msg("psst"));
        answers.release();
        await(() -> arrived("psst"));
    }

    @Test
    void twoPlayersWithTenSlowPhonesEachDoNotHoldUpAnother() throws Exception {
        notHeldUpBy(2, 10, false);
    }

    @Test
    void twentyPlayersWithASlowPhoneDoNotHoldUpAnother() throws Exception {
        notHeldUpBy(20, 1, false);
    }

    @Test
    void slowPhonesNobodyHasTriedDoNotGoBeforeOneThatAnswered() throws Exception {
        notHeldUpBy(20, 1, true);
    }

    @Test
    void phonesKnownToBeSlowLeaveOneThread() throws Exception {
        for (int i = 0; i < 4; i++) {
            phone(new PlayerRef(UUID.randomUUID(), "Slow" + i), "hang" + i);
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        gate = url -> url.contains("/hang") ? answers : null;
        retries = List.of();
        Pusher pusher = pusher(4);
        pusher.offer(death(0));
        // Waiting for their answers, so that a later send cannot take one of the four.
        await(() -> answers.getQueueLength() == 4);
        answers.release(4);
        pusher.offer(death(1));
        await(() -> toHanging() == 7);
        Thread.sleep(200);
        assertEquals(7, toHanging());
        // Without any of them timing out.
        pusher.offer(msg("psst"));
        await(() -> arrived("psst"));
    }

    @Test
    void aSlowPhoneStillGetsItsTurnWhileOthersKeepTheThreadsBusy() throws Exception {
        phone(ALEX, "hang01");
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        retries = List.of();
        Pusher pusher = pusher(1);
        PlayerRef kim = new PlayerRef(UUID.randomUUID(), "Kim");
        pusher.offer(new Event(1, 1, EventType.DEATH, kim, null, "d0", null, null, null));
        await(() -> sent.size() == 1);
        hold = new CountDownLatch(1);
        pusher.offer(msg("m0"));
        await(() -> sent.size() == 2);
        for (int i = 1; i < 20; i++) {
            pusher.offer(msg("m" + i));
        }
        pusher.offer(new Event(1, 1, EventType.DEATH, kim, null, "d1", null, null, null));
        hold.countDown();
        await(() -> sent.size() == 22);
        List<String> texts = sent.stream().map(Sent::text).toList();
        String slow = texts.stream().filter(text -> text.contains("d1")).findFirst().orElseThrow();
        assertTrue(texts.indexOf(slow) < texts.indexOf("m19"), texts.toString());
    }

    @Test
    void aNewAddressEndsThePause() throws Exception {
        String device = phones.pair(SAM);
        onlyPrivate(device, SAM, "hang01");
        retries = List.of();
        pause = Duration.ofMinutes(1);
        Pusher pusher = pusher(1);
        for (int i = 0; i < 4; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> sent.size() == 3);
        Thread.sleep(200);
        assertEquals(3, sent.size());
        onlyPrivate(device, SAM, "key001");
        await(() -> arrived("m3"));
        assertEquals("https://bark.example/key001", sent.get(3).url());
    }

    @Test
    void aTimeoutOfTheOldAddressDoesNotCountForTheNewOne() throws Exception {
        String device = phones.pair(SAM);
        onlyPrivate(device, SAM, "hang01");
        answers.release(2);
        gate = url -> url.endsWith("/hang01") ? answers : null;
        retries = List.of();
        pause = Duration.ofMinutes(1);
        Pusher pusher = pusher(1);
        for (int i = 0; i < 3; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> sent.size() == 3);
        onlyPrivate(device, SAM, "hang02");
        answers.release();
        for (int i = 3; i < 6; i++) {
            pusher.offer(msg("m" + i));
        }
        // Two timeouts of the new one are not enough for a pause.
        await(() -> sent.size() == 6);
    }

    @Test
    void aNewAddressDoesNotWaitForTheRetryOfTheOldOne() throws Exception {
        String device = phones.pair(SAM);
        onlyPrivate(device, SAM, "hang01");
        retries = List.of(Duration.ofMinutes(1));
        Pusher pusher = pusher(1);
        pusher.offer(msg("m0"));
        await(() -> sent.size() == 1);
        Thread.sleep(200);
        onlyPrivate(device, SAM, "key001");
        await(() -> sent.size() == 2);
        assertEquals("https://bark.example/key001", sent.get(1).url());
    }

    @Test
    void aNewAddressDoesNotWaitForARetryOfWhatWasOnTheWay() throws Exception {
        String device = phones.pair(SAM);
        onlyPrivate(device, SAM, "hang01");
        gate = url -> url.endsWith("/hang01") ? answers : null;
        retries = List.of(Duration.ofMinutes(1));
        Pusher pusher = pusher(1);
        pusher.offer(msg("m0"));
        await(() -> sent.size() == 1);
        onlyPrivate(device, SAM, "key001");
        answers.release();
        await(() -> sent.size() == 2);
        assertEquals("https://bark.example/key001", sent.get(1).url());
    }

    /** The other way round: the message waits, and slow phones nobody has tried come after it. */
    @Test
    void slowPhonesThatComeLaterDoNotHoldUpAMessageThatWaits() throws Exception {
        for (int i = 0; i < 4; i++) {
            phone(new PlayerRef(UUID.randomUUID(), "Slow" + i), "hang" + i);
        }
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        gate = url -> url.contains("/hang") ? answers : null;
        retries = List.of();
        Pusher pusher = pusher(4);
        pusher.offer(death(0));
        await(() -> answers.getQueueLength() == 4);
        pusher.offer(msg("psst"));
        for (int i = 4; i < 20; i++) {
            phone(new PlayerRef(UUID.randomUUID(), "Slow" + i), "hang" + i);
        }
        pusher.offer(death(1));
        // Two timeouts.
        answers.release(2);
        await(() -> arrived("psst"));
    }

    @Test
    void anotherTryStaysAheadOfWhatCameLater() throws Exception {
        onlyPrivate(phones.pair(SAM), SAM, "key001");
        failNext.set(3);
        retries = List.of(Duration.ofMillis(50), Duration.ofMillis(50), Duration.ofMillis(50));
        Pusher pusher = pusher(1);
        for (int i = 0; i < 6; i++) {
            pusher.offer(msg("m" + i));
        }
        await(() -> sent.size() == 9);
        assertEquals(List.of("m0", "m0", "m0", "m0", "m1", "m2", "m3", "m4", "m5"),
                sent.stream().map(Sent::text).toList());
    }

    @Test
    void nothingThatWaitedIsSentOnceThePlayerIsInTheGame() throws Exception {
        phone(SAM, "key001");
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        pusher.offer(msg("one"));
        await(() -> sent.size() == 1);
        pusher.offer(msg("two"));
        phones.game.online.add(SAM);
        hold.countDown();
        Thread.sleep(300);
        assertEquals(1, sent.size());
    }

    @Test
    void stoppingEndsTheTestsThatAreWaiting() throws Exception {
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        CompletableFuture<Pusher.TestResult> result = CompletableFuture.supplyAsync(
                () -> pusher.test("https://bark.example/key001", "en"));
        await(() -> sent.size() == 1);
        pusher.stopTests();
        assertEquals(Pusher.TestResult.FAILED, result.get(1, TimeUnit.SECONDS));
        assertEquals(Pusher.TestResult.FAILED, pusher.test("https://bark.example/key001", "en"));
    }

    @Test
    void closingDoesNotWaitForASlowServer() throws Exception {
        phone(SAM, "key001");
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        pusher.offer(msg("one"));
        pusher.offer(msg("two"));
        await(() -> sent.size() == 1);
        long start = System.nanoTime();
        pusher.close();
        Duration took = Duration.ofNanos(System.nanoTime() - start);
        assertTrue(took.toMillis() < 3000, took.toString());
        assertEquals(1, sent.size());
    }

    @Test
    void onlyTwoTestsWaitAtOnce() throws Exception {
        hold = new CountDownLatch(1);
        Pusher pusher = pusher(1);
        List<Thread> waiting = new ArrayList<>();
        for (int i = 0; i < 2; i++) {
            Thread thread = new Thread(() -> pusher.test("https://bark.example/key001", "en"));
            thread.start();
            waiting.add(thread);
        }
        await(() -> sent.size() == 2);
        assertEquals(Pusher.TestResult.BUSY, pusher.test("https://bark.example/key001", "en"));
        hold.countDown();
        for (Thread thread : waiting) {
            thread.join(5000);
        }
        assertEquals(Pusher.TestResult.SENT, pusher.test("https://bark.example/key001", "zh-Hant"));
        assertEquals("通知設定好了", sent.get(sent.size() - 1).text());
        assertEquals("Example Server", sent.get(sent.size() - 1).fields().get("title"));
    }
}
