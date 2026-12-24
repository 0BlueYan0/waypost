package waypost.common.store;

import java.io.BufferedReader;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryIteratorException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.Clock;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.Json;

/**
 * Events on disk, one JSON object per line, in a file per UTC day. Private messages go to their own
 * files.
 *
 * <p>Events are not held in memory: only the range of numbers in each file is, and reads parse the
 * files they need. Reads take no lock, so they never delay a write.
 */
public final class EventStore implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final Pattern FILE_NAME =
            Pattern.compile("(?:events|private)-(\\d{4}-\\d{2}-\\d{2})\\.jsonl");
    /** Anchored, so that nothing a player typed can pass for a number. */
    private static final Pattern LINE_SEQ = Pattern.compile("^\\{\"seq\":(\\d{1,18})(?!\\d)");
    /** Holds a number that no issued one exceeds, for when the newest event files are gone. */
    private static final String SEQUENCE_FILE = "sequence";
    private static final int RESERVED_AT_ONCE = 100;
    private static final int CLOSE_TIMEOUT_SECONDS = 5;

    private record Range(long min, long max) {
        Range with(Range other) {
            return new Range(Math.min(min, other.min), Math.max(max, other.max));
        }
    }

    private final Path dir;
    private final int retentionDays;
    private final Clock clock;
    private final Map<String, Range> files = new ConcurrentHashMap<>();
    /** Readers ignore anything newer, so a half finished write cannot make them skip a number. */
    volatile long lastSeq;
    /** Held while anything on disk changes. */
    final ReentrantLock writeLock = new ReentrantLock();
    private long reserved;
    private volatile boolean closed;
    /** Lets tests act at exact points; they do nothing otherwise. */
    Runnable beforePublish = () -> {};
    Runnable afterFileRead = () -> {};

    private EventStore(Path dir, int retentionDays, Clock clock) {
        this.dir = dir;
        this.retentionDays = retentionDays;
        this.clock = clock;
    }

    public static EventStore open(Path dir, int retentionDays, Clock clock) throws IOException {
        Files.createDirectories(dir);
        EventStore store = new EventStore(dir, retentionDays, clock);
        store.load();
        return store;
    }

    private void load() throws IOException {
        long highest = 0;
        try (DirectoryStream<Path> entries = Files.newDirectoryStream(dir)) {
            for (Path file : entries) {
                if (isEventFile(file)) {
                    highest = Math.max(highest, index(file));
                }
            }
        } catch (DirectoryIteratorException e) {
            throw e.getCause();
        }
        reserved = readSequenceFile();
        lastSeq = Math.max(highest, reserved);
    }

    /** Returns the highest number in the file, including lines that cannot be read any more. */
    private long index(Path file) throws IOException {
        long highest = 0;
        int number = 0;
        int unreadable = 0;
        int firstUnreadable = 0;
        String name = file.getFileName().toString();
        try (BufferedReader reader = reader(file)) {
            for (String line = reader.readLine(); line != null; line = reader.readLine()) {
                number++;
                Matcher seq = LINE_SEQ.matcher(line);
                if (seq.find()) {
                    highest = Math.max(highest, Long.parseLong(seq.group(1)));
                }
                Event event = parse(line);
                if (event != null) {
                    files.merge(name, new Range(event.seq(), event.seq()), Range::with);
                    highest = Math.max(highest, event.seq());
                } else if (unreadable++ == 0) {
                    firstUnreadable = number;
                }
            }
        }
        if (unreadable > 0) {
            // Never the line or the parser's message: either can hold a private message.
            LOG.warn("Skipping {} unreadable lines in {}, the first is line {}",
                    unreadable, name, firstUnreadable);
        }
        return highest;
    }

    /**
     * Gives the event the next number and writes it.
     *
     * @throws UncheckedIOException if it cannot be written; its number is not used again
     */
    public Event append(Event withoutSeq) {
        writeLock.lock();
        try {
            return appendLocked(withoutSeq);
        } finally {
            writeLock.unlock();
        }
    }

    private Event appendLocked(Event withoutSeq) {
        if (closed) {
            throw new IllegalStateException("the event store is closed");
        }
        long seq = lastSeq + 1;
        if (seq > reserved) {
            // Before the event, so that the number is on record however the server stops.
            writeSequenceFile(seq + RESERVED_AT_ONCE - 1);
        }
        Event event = new Event(seq, withoutSeq.time(), withoutSeq.type(), withoutSeq.player(),
                withoutSeq.to(), withoutSeq.text(), withoutSeq.key(), withoutSeq.args(),
                withoutSeq.source());
        String name = (event.type() == EventType.MSG ? "private-" : "events-")
                + LocalDate.ofInstant(Instant.ofEpochMilli(event.time()), ZoneOffset.UTC) + ".jsonl";
        try {
            appendLine(dir.resolve(name), Json.write(event));
            files.merge(name, new Range(seq, seq), Range::with);
            beforePublish.run();
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        } finally {
            lastSeq = seq;
        }
        return event;
    }

    private static void appendLine(Path file, String line) throws IOException {
        try (FileChannel channel = FileChannel.open(file,
                StandardOpenOption.CREATE, StandardOpenOption.READ, StandardOpenOption.WRITE)) {
            long end = channel.size();
            boolean torn = false;
            if (end > 0) {
                ByteBuffer last = ByteBuffer.allocate(1);
                channel.read(last, end - 1);
                torn = last.get(0) != '\n';
            }
            // A line cut off by a crash or a full disk must not swallow this one.
            ByteBuffer bytes = StandardCharsets.UTF_8.encode((torn ? "\n" : "") + line + "\n");
            while (bytes.hasRemaining()) {
                end += channel.write(bytes, end);
            }
        }
    }

    /** Events after {@code seq} that {@code viewer} may see, oldest first. */
    public List<Event> after(long seq, UUID viewer, int limit) {
        return seq == Long.MAX_VALUE
                ? List.of()
                : select(seq + 1, Long.MAX_VALUE, viewer, limit, false);
    }

    /** Events before {@code seq} that {@code viewer} may see, newest first. */
    public List<Event> before(long seq, UUID viewer, int limit) {
        return seq == Long.MIN_VALUE
                ? List.of()
                : select(Long.MIN_VALUE, seq - 1, viewer, limit, true);
    }

    private List<Event> select(long from, long to, UUID viewer, int limit, boolean newestFirst) {
        long high = Math.min(to, lastSeq);
        if (limit <= 0 || from > high) {
            return List.of();
        }
        List<Map.Entry<String, Range>> candidates = new ArrayList<>();
        files.forEach((name, range) -> {
            boolean visible = viewer != null || !name.startsWith("private-");
            if (visible && range.max() >= from && range.min() <= high) {
                candidates.add(Map.entry(name, range));
            }
        });
        // Days are not always in number order, for example after the clock was corrected.
        Comparator<Map.Entry<String, Range>> nearestFirst = newestFirst
                ? Comparator.comparingLong(e -> -e.getValue().max())
                : Comparator.comparingLong(e -> e.getValue().min());
        candidates.sort(nearestFirst);

        TreeMap<Long, Event> found =
                new TreeMap<>(newestFirst ? Comparator.<Long>reverseOrder() : Comparator.<Long>naturalOrder());
        for (Map.Entry<String, Range> candidate : candidates) {
            Range range = candidate.getValue();
            if (found.size() == limit && (newestFirst
                    ? range.max() < found.lastKey()
                    : range.min() > found.lastKey())) {
                break;
            }
            try (BufferedReader reader = reader(dir.resolve(candidate.getKey()))) {
                for (String line = reader.readLine(); line != null; line = reader.readLine()) {
                    Event event = parse(line);
                    if (event != null && event.seq() >= from && event.seq() <= high
                            && isVisible(event, viewer)) {
                        found.put(event.seq(), event);
                        if (found.size() > limit) {
                            found.pollLastEntry();
                        }
                    }
                }
                afterFileRead.run();
            } catch (NoSuchFileException e) {
                // Expired since the candidates were listed.
            } catch (IOException e) {
                // A file being expired leaves the index before it is deleted, and on Windows
                // opening it then fails in other ways than "no such file".
                if (files.containsKey(candidate.getKey())) {
                    throw new UncheckedIOException(e);
                }
            }
        }
        return List.copyOf(found.values());
    }

    /** Private messages only for their sender and receiver. The one rule for reads and live events. */
    public static boolean isVisible(Event event, UUID viewer) {
        if (event.type() != EventType.MSG) {
            return true;
        }
        return viewer != null
                && (event.player() != null && viewer.equals(event.player().uuid())
                        || event.to() != null && viewer.equals(event.to().uuid()));
    }

    /** Deletes the files of days older than the retention time. 0 keeps everything. */
    public void deleteExpired() {
        writeLock.lock();
        try {
            deleteExpiredLocked();
        } finally {
            writeLock.unlock();
        }
    }

    private void deleteExpiredLocked() {
        if (retentionDays <= 0 || closed) {
            return;
        }
        // Without this record, deleting the newest file would let its numbers be used again.
        if (reserved < lastSeq && !writeSequenceFile(lastSeq)) {
            return;
        }
        LocalDate oldest = LocalDate.ofInstant(clock.instant(), ZoneOffset.UTC).minusDays(retentionDays);
        try (DirectoryStream<Path> entries = Files.newDirectoryStream(dir)) {
            for (Path file : entries) {
                if (isEventFile(file) && isBefore(file, oldest)) {
                    String name = file.getFileName().toString();
                    // Out of the index first, so readers know a failure to open it is expected.
                    Range range = files.remove(name);
                    try {
                        Files.delete(file);
                    } catch (IOException e) {
                        if (range != null) {
                            files.put(name, range);
                        }
                        LOG.warn("Cannot delete the expired file {}", file, e);
                    }
                }
            }
        } catch (IOException | DirectoryIteratorException e) {
            LOG.warn("Cannot look for expired files in {}", dir, e);
        }
    }

    /**
     * Gives up after a few seconds if a write is stuck, so the game server can still stop. The
     * number reserved before that write already keeps numbers from being used again.
     */
    @Override
    public void close() {
        if (closed) {
            return;
        }
        closed = true;
        try {
            if (!writeLock.tryLock(CLOSE_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
                LOG.warn("A write is still running, closing the event store without waiting for it");
                return;
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return;
        }
        try {
            writeSequenceFile(lastSeq);
        } finally {
            writeLock.unlock();
        }
    }

    private static boolean isEventFile(Path file) {
        return FILE_NAME.matcher(file.getFileName().toString()).matches()
                && Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS);
    }

    private static boolean isBefore(Path file, LocalDate oldest) {
        Matcher name = FILE_NAME.matcher(file.getFileName().toString());
        try {
            return name.matches() && LocalDate.parse(name.group(1)).isBefore(oldest);
        } catch (DateTimeParseException e) {
            return false;
        }
    }

    /** Replaces invalid bytes instead of failing: a crash can cut a character in half. */
    private static BufferedReader reader(Path file) throws IOException {
        return new BufferedReader(
                new InputStreamReader(Files.newInputStream(file), StandardCharsets.UTF_8));
    }

    private static Event parse(String line) {
        try {
            return Json.readEvent(line);
        } catch (RuntimeException e) {
            return null;
        }
    }

    private long readSequenceFile() {
        Path file = dir.resolve(SEQUENCE_FILE);
        try {
            return Long.parseLong(Files.readString(file).trim());
        } catch (NoSuchFileException e) {
            return 0;
        } catch (IOException | NumberFormatException e) {
            LOG.warn("Cannot read {}, numbering continues from the event files", file, e);
            return 0;
        }
    }

    /** Replaced in one step, so a crash leaves the old number or the new one. */
    private boolean writeSequenceFile(long value) {
        Path file = dir.resolve(SEQUENCE_FILE);
        Path temporary = dir.resolve(SEQUENCE_FILE + ".tmp");
        try {
            try (FileChannel channel = FileChannel.open(temporary, StandardOpenOption.CREATE,
                    StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
                ByteBuffer bytes = StandardCharsets.UTF_8.encode(Long.toString(value));
                while (bytes.hasRemaining()) {
                    channel.write(bytes);
                }
                channel.force(true);
            }
            Files.move(temporary, file,
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
            reserved = value;
            return true;
        } catch (IOException e) {
            // The events themselves also carry their numbers, so recording goes on.
            LOG.warn("Cannot write {}", file, e);
            return false;
        }
    }
}
