package waypost.common.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.time.Clock;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;
import java.util.stream.LongStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.Json;
import waypost.common.PlayerRef;

class EventStoreTest {
    private static final Instant NOW = Instant.parse("2026-03-15T12:00:00Z");
    private static final Clock CLOCK = Clock.fixed(NOW, ZoneOffset.UTC);
    private static final PlayerRef ALEX = new PlayerRef(new UUID(0, 1), "Alex");
    private static final PlayerRef SAM = new PlayerRef(new UUID(0, 2), "Sam");
    private static final PlayerRef KIM = new PlayerRef(new UUID(0, 3), "Kim");
    private static final String PUBLIC_FILE = "events-2026-03-15.jsonl";
    private static final String PRIVATE_FILE = "private-2026-03-15.jsonl";

    @TempDir
    Path dir;

    private static Event chat(String text) {
        return chat(text, NOW);
    }

    private static Event chat(String text, Instant time) {
        return new Event(0, time.toEpochMilli(), EventType.CHAT, ALEX, null, text, null, null, "game");
    }

    private static Event msg(PlayerRef from, PlayerRef to, String text) {
        return new Event(0, NOW.toEpochMilli(), EventType.MSG, from, to, text, null, null, "game");
    }

    private EventStore open() throws IOException {
        return EventStore.open(dir, 30, CLOCK);
    }

    private static List<Long> seqs(List<Event> events) {
        return events.stream().map(Event::seq).toList();
    }

    private static List<Long> range(long from, long to) {
        return LongStream.rangeClosed(from, to).boxed().toList();
    }

    @Test
    void assignsSequenceNumbersAndKeepsEveryField() throws IOException {
        try (EventStore store = open()) {
            Event death = new Event(0, NOW.toEpochMilli(), EventType.DEATH, ALEX, null,
                    "Alex fell", "death.fall", List.of("Alex"), null);
            Event stored = store.append(death);
            assertEquals(1, stored.seq());
            assertEquals(2, store.append(chat("hi")).seq());
            assertEquals(stored, store.after(0, null, 1).get(0));
        }
    }

    @Test
    void afterIsOldestFirstAndBeforeIsNewestFirst() throws IOException {
        try (EventStore store = open()) {
            for (int i = 1; i <= 6; i++) {
                store.append(i % 2 == 0 ? msg(ALEX, SAM, "m" + i) : chat("c" + i));
            }
            assertEquals(List.of(3L, 4L, 5L), seqs(store.after(2, SAM.uuid(), 3)));
            assertEquals(List.of(4L, 3L, 2L), seqs(store.before(5, SAM.uuid(), 3)));
            assertEquals(List.of(), store.after(6, SAM.uuid(), 3));
            assertEquals(List.of(), store.before(1, SAM.uuid(), 3));
            assertEquals(List.of(), store.after(0, SAM.uuid(), 0));
            // Numbers come from HTTP requests, so the extremes must not wrap around.
            assertEquals(List.of(), store.after(Long.MAX_VALUE, SAM.uuid(), 3));
            assertEquals(List.of(), store.before(Long.MIN_VALUE, SAM.uuid(), 3));
        }
    }

    @Test
    void ordersBySequenceWhenTheClockWentBack() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("one", NOW));
            store.append(chat("two", NOW.minusSeconds(3 * 86400)));
            store.append(chat("three", NOW));
            store.append(chat("four", NOW.minusSeconds(3 * 86400)));
            assertEquals(List.of(1L, 2L, 3L), seqs(store.after(0, null, 3)));
            assertEquals(List.of(4L, 3L, 2L), seqs(store.before(Long.MAX_VALUE, null, 3)));
        }
    }

    @Test
    void privateMessagesReachOnlySenderAndReceiver() throws IOException {
        try (EventStore store = open()) {
            store.append(msg(ALEX, SAM, "secret plan"));
            // Same names on other accounts must not be able to read it.
            UUID impostor = new UUID(9, 9);
            for (UUID viewer : List.of(ALEX.uuid(), SAM.uuid())) {
                assertEquals(1, store.after(0, viewer, 10).size());
                assertEquals(1, store.before(Long.MAX_VALUE, viewer, 10).size());
            }
            for (UUID viewer : new UUID[] {KIM.uuid(), impostor, null}) {
                assertEquals(List.of(), store.after(0, viewer, 10));
                assertEquals(List.of(), store.before(Long.MAX_VALUE, viewer, 10));
            }
        }
        assertFalse(Files.exists(dir.resolve(PUBLIC_FILE)));
        assertTrue(Files.readString(dir.resolve(PRIVATE_FILE)).contains("secret plan"));
    }

    @Test
    void continuesNumberingAfterReopening() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("a"));
            store.append(msg(ALEX, SAM, "b"));
            store.append(chat("c"));
        }
        try (EventStore store = open()) {
            assertEquals(4, store.append(chat("d")).seq());
            assertEquals(range(1, 4), seqs(store.after(0, ALEX.uuid(), 10)));
        }
    }

    @Test
    void brokenLastLineIsSkippedAndItsNumberIsNotReused() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("a"));
            store.append(chat("b"));
            store.append(chat("c"));
        }
        Files.writeString(dir.resolve(PUBLIC_FILE), "{\"seq\":4,\"ty", StandardOpenOption.APPEND);
        try (EventStore store = open()) {
            assertEquals(range(1, 3), seqs(store.after(0, null, 10)));
            Event next = store.append(chat("d"));
            assertEquals(5, next.seq());
            List<String> lines = Files.readAllLines(dir.resolve(PUBLIC_FILE));
            assertEquals(Json.write(next), lines.get(lines.size() - 1));
            assertEquals(List.of(1L, 2L, 3L, 5L), seqs(store.after(0, null, 10)));
        }
    }

    @Test
    void skipsBadAndUnknownLinesWithoutLoggingTheirContent() throws IOException {
        Event first = new Event(1, NOW.toEpochMilli(), EventType.MSG, ALEX, SAM, "a", null, null, "game");
        Event last = new Event(4, NOW.toEpochMilli(), EventType.MSG, ALEX, SAM, "d", null, null, "game");
        Files.writeString(dir.resolve(PRIVATE_FILE), Json.write(first) + "\n"
                + "{\"seq\":2,\"time\":1,\"type\":\"wave\",\"text\":\"hush-one\"}\n"
                + "hush-two not json\n"
                + Json.write(last) + "\n");
        PrintStream original = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try (EventStore store = open()) {
            assertEquals(List.of(1L, 4L), seqs(store.after(0, ALEX.uuid(), 10)));
            assertEquals(5, store.append(chat("e")).seq());
        } finally {
            System.setErr(original);
        }
        String logged = log.toString(StandardCharsets.UTF_8);
        assertTrue(logged.contains(PRIVATE_FILE), logged);
        assertFalse(logged.contains("hush"), logged);
    }

    @Test
    void readsPastAHalfWrittenMultibyteCharacter() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("a"));
        }
        Files.write(dir.resolve(PUBLIC_FILE), new byte[] {'{', (byte) 0xE4}, StandardOpenOption.APPEND);
        try (EventStore store = open()) {
            store.append(chat("中文"));
            assertEquals(List.of("a", "中文"),
                    store.after(0, null, 10).stream().map(Event::text).toList());
        }
    }

    @Test
    void deletesOnlyExpiredEventFiles() throws IOException {
        LocalDate today = LocalDate.ofInstant(NOW, ZoneOffset.UTC);
        List<String> expired = List.of(
                "events-" + today.minusDays(31) + ".jsonl", "private-" + today.minusDays(31) + ".jsonl");
        List<String> kept = List.of(
                "events-" + today.minusDays(30) + ".jsonl", "private-" + today.minusDays(30) + ".jsonl",
                "notes.txt", "events-2000-01-01.jsonl.bak", "old-events-2000-01-01.jsonl",
                "events-2000-99-99.jsonl", "events-2000-1-1.jsonl", "sub/events-2000-01-01.jsonl");
        Files.createDirectories(dir.resolve("sub"));
        for (String name : Stream.concat(expired.stream(), kept.stream()).toList()) {
            Files.writeString(dir.resolve(name), "x\n");
        }
        try (EventStore store = open()) {
            store.deleteExpired();
        }
        for (String name : expired) {
            assertFalse(Files.exists(dir.resolve(name)), name);
        }
        for (String name : kept) {
            assertTrue(Files.exists(dir.resolve(name)), name);
        }
    }

    @Test
    void zeroRetentionKeepsEverything() throws IOException {
        Path ancient = dir.resolve("events-2000-01-01.jsonl");
        Files.writeString(ancient, "x\n");
        try (EventStore store = EventStore.open(dir, 0, CLOCK)) {
            store.deleteExpired();
        }
        assertTrue(Files.exists(ancient));
    }

    @Test
    void numbersSurviveWhenEveryFileExpires() throws IOException {
        Instant old = NOW.minusSeconds(40 * 86400);
        try (EventStore store = open()) {
            store.append(chat("a", old));
            store.append(chat("b", old));
            store.deleteExpired();
            assertEquals(List.of(), store.after(0, null, 10));
        }
        try (EventStore store = open()) {
            assertEquals(3, store.append(chat("c")).seq());
        }
    }

    @Test
    void numbersSurviveWhenTheNewestFileIsGoneAfterACrash() throws IOException {
        EventStore crashed = open();
        crashed.append(chat("a"));
        crashed.append(chat("b"));
        crashed.append(chat("c"));
        Files.delete(dir.resolve(PUBLIC_FILE));
        try (EventStore store = open()) {
            assertTrue(store.append(chat("d")).seq() > 3);
        }
    }

    @Test
    void anUnreadableSequenceFileFallsBackToTheEventFiles() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("a"));
        }
        Files.writeString(dir.resolve("sequence"), "");
        try (EventStore store = open()) {
            assertEquals(2, store.append(chat("b")).seq());
        }
    }

    @Test
    void appendingAfterCloseFails() throws IOException {
        EventStore store = open();
        store.close();
        assertThrows(IllegalStateException.class, () -> store.append(chat("a")));
    }

    /** A reader that resumes from the last number it saw must never skip one. */
    @Test
    void eventsWrittenDuringAReadDoNotMakeItSkipNumbers() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("one"));
            store.append(msg(ALEX, SAM, "two"));
            // The public file is read first. 3 lands in it afterwards, 4 in the file still to read.
            store.afterFileRead = () -> {
                store.afterFileRead = () -> {};
                store.append(chat("three"));
                store.append(msg(ALEX, SAM, "four"));
            };
            assertEquals(List.of(1L, 2L), seqs(store.after(0, ALEX.uuid(), 10)));
            assertEquals(List.of(3L, 4L), seqs(store.after(2, ALEX.uuid(), 10)));
        }
    }

    @Test
    void aReadInProgressDoesNotDelayAWrite() throws Exception {
        try (EventStore store = open()) {
            store.append(chat("one"));
            CountDownLatch reading = new CountDownLatch(1);
            CountDownLatch release = new CountDownLatch(1);
            store.afterFileRead = () -> {
                reading.countDown();
                try {
                    release.await();
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            };
            CompletableFuture<List<Event>> reader =
                    CompletableFuture.supplyAsync(() -> store.after(0, null, 10));
            try {
                assertTrue(reading.await(10, TimeUnit.SECONDS));
                // Another thread than the reader: a lock would let the reading thread in again.
                CompletableFuture.supplyAsync(() -> store.append(chat("two")))
                        .get(5, TimeUnit.SECONDS);
            } finally {
                release.countDown();
                reader.get(10, TimeUnit.SECONDS);
            }
        }
    }

    @Test
    void aNumberIsPublishedOnlyAfterItsLineIsWritten() throws IOException {
        try (EventStore store = open()) {
            List<String> seen = new ArrayList<>();
            store.beforePublish = () -> {
                try {
                    seen.add(store.lastSeq + " " + Files.readAllLines(dir.resolve(PUBLIC_FILE)).size());
                } catch (IOException e) {
                    throw new UncheckedIOException(e);
                }
            };
            store.append(chat("a"));
            store.append(chat("b"));
            assertEquals(List.of("0 1", "1 2"), seen);
        }
    }

    @Test
    void afterSurvivesFilesExpiringWhileItReads() throws Exception {
        readWhileExpiring(store -> store.after(0, ALEX.uuid(), 200));
    }

    @Test
    void beforeSurvivesFilesExpiringWhileItReads() throws Exception {
        readWhileExpiring(store -> store.before(Long.MAX_VALUE, ALEX.uuid(), 200));
    }

    /** Windows refuses to open a file that is being deleted, with a different error than usual. */
    private void readWhileExpiring(Consumer<EventStore> read) throws Exception {
        for (int round = 0; round < 80; round++) {
            Path folder = Files.createDirectory(dir.resolve("round" + round));
            for (int day = 1; day <= 30; day++) {
                Instant time = NOW.minusSeconds((40 + day) * 86400L);
                Event event = new Event(day, time.toEpochMilli(), EventType.CHAT, ALEX, null,
                        "old", null, null, "game");
                String date = LocalDate.ofInstant(time, ZoneOffset.UTC).toString();
                Files.writeString(folder.resolve("events-" + date + ".jsonl"), Json.write(event) + "\n");
            }
            try (EventStore store = EventStore.open(folder, 30, CLOCK)) {
                AtomicBoolean done = new AtomicBoolean();
                CountDownLatch reading = new CountDownLatch(1);
                CompletableFuture<Void> reader = CompletableFuture.runAsync(() -> {
                    do {
                        reading.countDown();
                        read.accept(store);
                    } while (!done.get());
                });
                assertTrue(reading.await(10, TimeUnit.SECONDS));
                store.deleteExpired();
                done.set(true);
                reader.get(30, TimeUnit.SECONDS);
                assertEquals(List.of(), store.after(0, ALEX.uuid(), 200));
            }
        }
    }

    @Test
    void aFileThatIsStillThereButCannotBeReadIsAnError() throws IOException {
        try (EventStore store = open()) {
            store.append(chat("a"));
            Files.delete(dir.resolve(PUBLIC_FILE));
            Files.createDirectory(dir.resolve(PUBLIC_FILE));
            assertThrows(UncheckedIOException.class, () -> store.after(0, null, 10));
        }
    }

    @Test
    void aFileThatCannotBeDeletedStaysReadable() throws IOException {
        Instant old = NOW.minusSeconds(40 * 86400);
        try (EventStore store = open()) {
            store.append(chat("a", old));
            Path file = dir.resolve("events-" + LocalDate.ofInstant(old, ZoneOffset.UTC) + ".jsonl");
            file.toFile().setWritable(false);
            try {
                store.deleteExpired();
                // Only Windows refuses to delete a read-only file.
                assumeTrue(Files.exists(file));
                assertEquals(1, store.after(0, null, 10).size());
            } finally {
                file.toFile().setWritable(true);
            }
        }
    }

    @Test
    void closeDoesNotWaitForeverForAStuckWrite() throws Exception {
        EventStore store = open();
        store.append(chat("a"));
        String recorded = Files.readString(dir.resolve("sequence"));
        CountDownLatch held = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        Thread stuck = new Thread(() -> {
            store.writeLock.lock();
            try {
                held.countDown();
                release.await();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            } finally {
                store.writeLock.unlock();
            }
        });
        stuck.setDaemon(true);
        stuck.start();
        try {
            assertTrue(held.await(10, TimeUnit.SECONDS));
            CompletableFuture.runAsync(store::close).get(15, TimeUnit.SECONDS);
            assertEquals(recorded, Files.readString(dir.resolve("sequence")));
        } finally {
            release.countDown();
            stuck.join(10_000);
        }
        assertThrows(IllegalStateException.class, () -> store.append(chat("b")));
    }
}
