package waypost.common.store;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;

@Timeout(60)
class EventPipelineTest {
    private static final Instant NOW = Instant.parse("2026-03-15T12:00:00Z");
    private static final Clock CLOCK = Clock.fixed(NOW, ZoneOffset.UTC);
    private static final PlayerRef ALEX = new PlayerRef(new UUID(0, 1), "Alex");
    private static final PlayerRef SAM = new PlayerRef(new UUID(0, 2), "Sam");

    @TempDir
    Path dir;

    private static Event event(EventType type, String text) {
        return new Event(0, NOW.toEpochMilli(), type, ALEX, type == EventType.MSG ? SAM : null,
                text, null, null, "game");
    }

    private EventStore open() throws IOException {
        return EventStore.open(dir, 30, CLOCK);
    }

    private static List<String> texts(EventStore store) {
        return store.after(0, ALEX.uuid(), 100).stream().map(Event::text).toList();
    }

    /** Holds the writer thread inside the first {@code onStored}, so the queue can be filled. */
    private static final class Gate {
        final CountDownLatch entered = new CountDownLatch(1);
        final CountDownLatch open = new CountDownLatch(1);

        void pass() {
            entered.countDown();
            try {
                open.await();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    private static String captureLog(Runnable action) {
        PrintStream original = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try {
            action.run();
        } finally {
            System.setErr(original);
        }
        return log.toString(StandardCharsets.UTF_8);
    }

    @Test
    void writesOnItsOwnDaemonThreadAndCloseFlushesTheQueue() throws IOException {
        List<Thread> threads = new CopyOnWriteArrayList<>();
        try (EventStore store = open()) {
            EventPipeline pipeline =
                    new EventPipeline(store, 100, e -> threads.add(Thread.currentThread()));
            for (int i = 0; i < 50; i++) {
                pipeline.offer(event(EventType.CHAT, "c" + i));
            }
            pipeline.close();
            assertEquals(50, texts(store).size());
            assertEquals(50, threads.size());
            assertTrue(threads.get(0).isDaemon());
            assertFalse(threads.get(0) == Thread.currentThread());
            assertDoesNotThrow(() -> pipeline.offer(event(EventType.CHAT, "late")));
            assertDoesNotThrow(pipeline::close);
            assertEquals(50, texts(store).size());
        }
    }

    @Test
    void fullQueueDropsTheOldestEventThatIsNotAMessage() throws Exception {
        Gate gate = new Gate();
        try (EventStore store = open()) {
            try (EventPipeline pipeline = new EventPipeline(store, 4, e -> gate.pass())) {
                pipeline.offer(event(EventType.SERVER_START, "start"));
                assertTrue(gate.entered.await(10, TimeUnit.SECONDS));
                pipeline.offer(event(EventType.CHAT, "kept"));
                pipeline.offer(event(EventType.JOIN, "j1"));
                pipeline.offer(event(EventType.JOIN, "j2"));
                pipeline.offer(event(EventType.JOIN, "j3"));
                pipeline.offer(event(EventType.MSG, "m"));
                gate.open.countDown();
            }
            assertEquals(List.of("start", "kept", "j2", "j3", "m"), texts(store));
        }
    }

    @Test
    void fullQueueOfMessagesDropsTheNewOneAndLogsWithoutItsText() throws Exception {
        Gate gate = new Gate();
        try (EventStore store = open()) {
            String log;
            try (EventPipeline pipeline = new EventPipeline(store, 4, e -> gate.pass())) {
                pipeline.offer(event(EventType.SERVER_START, "start"));
                assertTrue(gate.entered.await(10, TimeUnit.SECONDS));
                pipeline.offer(event(EventType.CHAT, "c1"));
                pipeline.offer(event(EventType.MSG, "m2"));
                pipeline.offer(event(EventType.CHAT, "c3"));
                pipeline.offer(event(EventType.MSG, "m4"));
                log = captureLog(() -> pipeline.offer(event(EventType.MSG, "hush")));
                gate.open.countDown();
            }
            assertTrue(log.contains("msg"), log);
            assertFalse(log.contains("hush"), log);
            assertEquals(List.of("start", "c1", "m2", "c3", "m4"), texts(store));
        }
    }

    @Test
    void aFailedWriteIsLoggedWithoutContentAndLaterEventsStillWork() throws IOException {
        // A directory where the public file belongs makes every public write fail.
        Files.createDirectory(dir.resolve("events-2026-03-15.jsonl"));
        try (EventStore store = open()) {
            String log = captureLog(() -> {
                try (EventPipeline pipeline = new EventPipeline(store, 10, e -> {})) {
                    assertDoesNotThrow(() -> pipeline.offer(event(EventType.CHAT, "lost")));
                    pipeline.offer(event(EventType.MSG, "stored"));
                }
            });
            assertTrue(log.contains("chat"), log);
            assertEquals(List.of("stored"), texts(store));
        }
    }

    @Test
    void aThrowingListenerDoesNotStopThePipelineOrLeakMessages() throws IOException {
        try (EventStore store = open()) {
            String log = captureLog(() -> {
                try (EventPipeline pipeline = new EventPipeline(store, 10, e -> {
                    throw new IllegalStateException("cannot handle " + e);
                })) {
                    pipeline.offer(event(EventType.MSG, "hush"));
                    pipeline.offer(event(EventType.CHAT, "next"));
                }
            });
            assertTrue(log.contains("IllegalStateException"), log);
            assertFalse(log.contains("hush"), log);
            assertEquals(List.of("hush", "next"), texts(store));
        }
    }

    @Test
    void anErrorWhileStoringDoesNotEndTheWriterThread() {
        List<String> stored = new CopyOnWriteArrayList<>();
        String log = captureLog(() -> {
            try (EventPipeline pipeline = new EventPipeline(event -> {
                if (!event.text().equals("next")) {
                    throw new AssertionError("cannot store " + event);
                }
                return event;
            }, 10, e -> stored.add(e.text()), Duration.ofSeconds(5))) {
                pipeline.offer(event(EventType.MSG, "hush"));
                pipeline.offer(event(EventType.CHAT, "lost"));
                pipeline.offer(event(EventType.CHAT, "next"));
            }
        });
        assertEquals(List.of("next"), stored);
        assertTrue(log.contains("java.lang.AssertionError"), log);
        assertFalse(log.contains("hush"), log);
    }

    @Test
    void closeGivesUpAfterItsTimeLimit() throws Exception {
        Gate gate = new Gate();
        try (EventStore store = open()) {
            EventPipeline pipeline =
                    new EventPipeline(store::append, 10, e -> gate.pass(), Duration.ofMillis(200));
            pipeline.offer(event(EventType.CHAT, "stuck"));
            assertTrue(gate.entered.await(10, TimeUnit.SECONDS));
            long start = System.nanoTime();
            pipeline.close();
            assertTrue(System.nanoTime() - start < TimeUnit.SECONDS.toNanos(5));
            gate.open.countDown();
        }
    }
}
