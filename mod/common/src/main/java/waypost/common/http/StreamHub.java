package waypost.common.http;

import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.Event;
import waypost.common.Json;
import waypost.common.store.EventStore;

/**
 * The open event streams. Each one has a thread and a bounded queue, so a phone that stops reading
 * only holds up itself. A stream that falls behind is dropped rather than skipping events: the phone
 * then asks again for everything after the last one it got.
 */
final class StreamHub {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int MAX_STREAMS = 64;
    private static final int PAGE = 500;
    /** Between the two halves of a ping. */
    private static final int PING_PAUSE_MILLIS = 50;

    private final EventStore events;
    private final long pingNanos;
    private final int capacity;
    private final Set<Stream> streams = new HashSet<>();
    private boolean closing;

    StreamHub(EventStore events, Duration ping, int capacity) {
        this.events = events;
        this.pingNanos = ping.toNanos();
        this.capacity = capacity;
    }

    /**
     * Events published from now on are kept for the stream until it is started.
     *
     * @param allowed whether the stream may still receive anything
     * @return null if no more streams can be opened
     */
    synchronized Stream subscribe(UUID viewer, BooleanSupplier allowed) {
        if (closing || streams.size() >= MAX_STREAMS) {
            return null;
        }
        Stream stream = new Stream(viewer, allowed);
        streams.add(stream);
        return stream;
    }

    private synchronized List<Stream> open() {
        return new ArrayList<>(streams);
    }

    void publish(Event event) {
        for (Stream stream : open()) {
            if (EventStore.isVisible(event, stream.viewer)) {
                stream.offer(event);
            }
        }
    }

    /** Drops the streams that are no longer allowed, also those stuck in a write. */
    void check() {
        for (Stream stream : open()) {
            if (!stream.isAllowed()) {
                stream.kill();
            }
        }
    }

    /** Lets every stream send what is waiting, and drops those that have not finished in time. */
    void shutdown(Duration drain) {
        synchronized (this) {
            closing = true;
        }
        List<Stream> open = open();
        open.forEach(Stream::finish);
        join(open, drain);
        open.forEach(Stream::kill);
        join(open, Duration.ofSeconds(1));
    }

    private static void join(List<Stream> streams, Duration time) {
        long end = System.nanoTime() + time.toNanos();
        try {
            for (Stream stream : streams) {
                Thread thread = stream.thread();
                long left = end - System.nanoTime();
                if (thread != null && left > 0) {
                    TimeUnit.NANOSECONDS.timedJoin(thread, left);
                }
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    final class Stream {
        private final UUID viewer;
        private final BooleanSupplier allowed;
        private final ArrayDeque<Event> queue = new ArrayDeque<>();
        private Thread thread;
        /** No further event may be sent. */
        private volatile boolean dead;
        /** Send what is waiting and end. */
        private volatile boolean finishing;

        private Stream(UUID viewer, BooleanSupplier allowed) {
            this.viewer = viewer;
            this.allowed = allowed;
        }

        synchronized void start(HttpExchange exchange, long after) {
            thread = new Thread(() -> run(exchange, after), "waypost-stream");
            thread.setDaemon(true);
            thread.start();
        }

        /** For a stream that was never started. */
        void discard() {
            synchronized (StreamHub.this) {
                streams.remove(this);
            }
        }

        private synchronized Thread thread() {
            return thread;
        }

        private synchronized void offer(Event event) {
            if (dead) {
                return;
            }
            if (queue.size() >= capacity) {
                LOG.info("A phone reads too slowly, closing its event stream");
                queue.clear();
                kill();
                return;
            }
            queue.add(event);
            notifyAll();
        }

        /** Interrupting also ends a write to a client that does not read, by closing the socket. */
        private synchronized void kill() {
            if (dead) {
                return;
            }
            dead = true;
            if (thread != null) {
                thread.interrupt();
            }
        }

        private synchronized void finish() {
            finishing = true;
            notifyAll();
        }

        private boolean isAllowed() {
            try {
                return allowed.getAsBoolean();
            } catch (Throwable e) {
                LOG.error("Cannot check whether an event stream is still allowed",
                        WaypostServer.withoutMessages(e, 0));
                return false;
            }
        }

        private void run(HttpExchange exchange, long after) {
            try {
                OutputStream out = exchange.getResponseBody();
                write(out, ": ping\n\n");
                long nextPing = System.nanoTime() + pingNanos;
                long sent = after;
                // What is stored already, a page at a time.
                for (boolean more = true; more; ) {
                    if (dead || finishing) {
                        return;
                    }
                    List<Event> page = events.after(sent, viewer, PAGE);
                    for (Event event : page) {
                        if (dead || finishing || !send(out, event)) {
                            return;
                        }
                        sent = event.seq();
                    }
                    long upTo = sent;
                    synchronized (this) {
                        queue.removeIf(event -> event.seq() <= upTo);
                    }
                    more = page.size() == PAGE;
                }
                while (!dead) {
                    Event event;
                    synchronized (this) {
                        for (long left = nextPing - System.nanoTime();
                                queue.isEmpty() && !dead && !finishing && left > 0;
                                left = nextPing - System.nanoTime()) {
                            TimeUnit.NANOSECONDS.timedWait(this, left);
                        }
                        event = queue.poll();
                    }
                    if (dead || event == null && finishing) {
                        return;
                    }
                    if (event != null && event.seq() > sent) {
                        if (!send(out, event)) {
                            return;
                        }
                        sent = event.seq();
                    }
                    if (System.nanoTime() - nextPing >= 0) {
                        if (!isAllowed()) {
                            return;
                        }
                        ping(out);
                        nextPing = System.nanoTime() + pingNanos;
                    }
                }
            } catch (InterruptedException | IOException e) {
                // Dropped, or the phone went away.
            } catch (Throwable e) {
                // Reading is interrupted too when the stream is dropped.
                if (!dead) {
                    LOG.error("An event stream failed", WaypostServer.withoutMessages(e, 0));
                }
            } finally {
                // Closing first reads the body the request announced, which may never come. Only
                // a stream that ends because the server stops waits for that, until it is killed.
                synchronized (this) {
                    if (dead || !finishing) {
                        dead = true;
                        Thread.currentThread().interrupt();
                    }
                }
                try {
                    exchange.close();
                } finally {
                    discard();
                }
            }
        }

        private boolean send(OutputStream out, Event event) throws IOException {
            if (!isAllowed()) {
                return false;
            }
            write(out, "data: " + Json.write(event) + "\n\n");
            return true;
        }

        /**
         * In two writes: the first to a client that has gone still succeeds, and only the one after
         * its answer fails.
         */
        private void ping(OutputStream out) throws IOException, InterruptedException {
            write(out, ": ping\n");
            Thread.sleep(PING_PAUSE_MILLIS);
            write(out, "\n");
        }

        private void write(OutputStream out, String text) throws IOException {
            out.write(text.getBytes(StandardCharsets.UTF_8));
            out.flush();
        }
    }
}
