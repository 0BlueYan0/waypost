package waypost.common.store;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.Closeable;
import java.io.IOException;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.Base64;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.TreeMap;
import java.util.UUID;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The skins of the players seen most recently, as the hashes under which Minecraft publishes them.
 * The apps fetch the picture of a head by that hash.
 *
 * <p>Values are parsed, compared and saved on a thread of their own, so that the game does not wait.
 */
public final class Skins implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int MAX_PLAYERS = 500;
    private static final Duration RETRY = Duration.ofMinutes(1);
    /** Far more than are ever online at once, so that nobody's value is parsed every time. */
    private static final int MAX_VALUES = 4096;
    /** Updates that may wait, for a disk that hangs. Every update names everyone who is online. */
    private static final int MAX_WAITING = 1000;
    private static final String HOST = "textures.minecraft.net";
    /** Minecraft leaves out leading zeros, so a hash can be shorter than 64 characters. */
    private static final Pattern HASH = Pattern.compile("[0-9a-f]{56,64}");
    private static final Pattern PATH = Pattern.compile("/texture/(" + HASH.pattern() + ")");

    /**
     * What the apps are sent.
     *
     * @param etag changes with the content only, so it stays the same over a restart
     */
    public record Listing(String json, String etag) {}

    private final Path file;
    private final Duration retry;
    private final Function<String, Optional<String>> parser;
    private final ScheduledThreadPoolExecutor worker = new ScheduledThreadPoolExecutor(1, task -> {
        Thread thread = new Thread(task, "waypost-skins");
        thread.setDaemon(true);
        return thread;
    });
    /** Not yet looked at, oldest first. Guarded by itself. */
    private final ArrayDeque<Map<UUID, String>> pending = new ArrayDeque<>();
    private boolean closed;
    /** The one not seen for the longest time comes first. Only the worker changes it. */
    private final LinkedHashMap<UUID, String> hashes = new LinkedHashMap<>(16, 0.75f, true);
    /** The value last parsed for each player: most sightings bring the same one again. */
    private final LinkedHashMap<UUID, Parsed> values = new LinkedHashMap<>(16, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<UUID, Parsed> eldest) {
            return size() > MAX_VALUES;
        }
    };
    /** Whether the file is behind the list, and the next attempt to write it. For the worker. */
    private boolean unsaved;
    private Future<?> again;
    private volatile Listing listing;

    private record Parsed(String value, Optional<String> hash) {}

    private Skins(Path file, Duration retry, Function<String, Optional<String>> parser) {
        this.file = file;
        this.retry = retry;
        this.parser = parser;
        // Closing writes by itself and does not wait for a later attempt.
        worker.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
    }

    /** A missing or broken file starts empty: players fill it again as they join. */
    public static Skins open(Path file) {
        return open(file, RETRY, Skins::hash);
    }

    /** With another interval between attempts to write, and another parser, for tests. */
    static Skins open(Path file, Duration retry, Function<String, Optional<String>> parser) {
        Skins skins = new Skins(file, retry, parser);
        try {
            Map<UUID, String> saved = read(file);
            saved.keySet().stream().limit(Math.max(0, saved.size() - MAX_PLAYERS)).toList()
                    .forEach(saved::remove);
            skins.hashes.putAll(saved);
        } catch (NoSuchFileException e) {
            // The first start.
        } catch (IOException | RuntimeException | StackOverflowError e) {
            LOG.warn("Cannot read {}, the skins of players are collected again", file, e);
        }
        skins.listing = skins.list();
        return skins;
    }

    /**
     * The skin in a {@code textures} property of a game profile. Empty for anything else than a
     * skin on Mojang's server, so that nobody can make a phone load another address.
     */
    public static Optional<String> hash(String textures) {
        try {
            String json = new String(Base64.getDecoder().decode(textures), StandardCharsets.UTF_8);
            URI url = new URI(JsonParser.parseString(json).getAsJsonObject()
                    .getAsJsonObject("textures")
                    .getAsJsonObject("SKIN")
                    .getAsJsonPrimitive("url")
                    .getAsString());
            boolean web = "http".equalsIgnoreCase(url.getScheme())
                    || "https".equalsIgnoreCase(url.getScheme());
            // The whole authority, which rules out user information and ports.
            if (!web || !HOST.equalsIgnoreCase(url.getRawAuthority())
                    || url.getRawQuery() != null || url.getRawFragment() != null) {
                return Optional.empty();
            }
            var path = PATH.matcher(url.getRawPath());
            return path.matches() ? Optional.of(path.group(1)) : Optional.empty();
        } catch (URISyntaxException | RuntimeException | StackOverflowError e) {
            return Optional.empty();
        }
    }

    /**
     * Takes the {@code textures} values of players who are in the game. Safe on the game thread:
     * does not parse, wait for the disk or throw.
     */
    public void see(Map<UUID, String> textures) {
        Map<UUID, String> seen = new LinkedHashMap<>(textures);
        seen.values().removeIf(Objects::isNull);
        synchronized (pending) {
            if (closed || seen.isEmpty()) {
                return;
            }
            boolean idle = pending.isEmpty();
            if (pending.size() >= MAX_WAITING) {
                pending.removeFirst();
            }
            pending.add(seen);
            if (idle) {
                worker.execute(this::takeIn);
            }
        }
    }

    public Listing listing() {
        return listing;
    }

    /** Waits until everything seen so far has been taken in, for tests. */
    void settle() {
        try {
            worker.submit(() -> {}).get(20, TimeUnit.SECONDS);
        } catch (InterruptedException | ExecutionException | TimeoutException e) {
            throw new IllegalStateException(e);
        }
    }

    private void takeIn() {
        try {
            List<Map<UUID, String>> updates;
            synchronized (pending) {
                updates = List.copyOf(pending);
                pending.clear();
            }
            boolean changed = false;
            for (Map<UUID, String> update : updates) {
                changed |= takeIn(update);
            }
            if (changed) {
                listing = list();
                unsaved = true;
            }
            if (unsaved && again == null) {
                save();
            }
        } catch (Throwable e) {
            LOG.error("Cannot take in the skins of players", e);
        }
    }

    /** @return whether the list changed. Being seen alone only changes the order. */
    private boolean takeIn(Map<UUID, String> update) {
        // Moves everyone who is here to the end of the order, before anyone has to leave the list.
        update.keySet().forEach(hashes::get);
        boolean changed = false;
        for (Map.Entry<UUID, String> player : update.entrySet()) {
            Parsed last = values.get(player.getKey());
            if (last == null || !last.value().equals(player.getValue())) {
                last = new Parsed(player.getValue(), parser.apply(player.getValue()));
                values.put(player.getKey(), last);
            }
            if (last.hash().isEmpty()) {
                continue;
            }
            String known = hashes.get(player.getKey());
            if (last.hash().get().equals(known)) {
                continue;
            }
            if (known == null && hashes.size() >= MAX_PLAYERS) {
                UUID eldest = hashes.keySet().iterator().next();
                // With more players online than are kept, the list would change at every update.
                if (update.containsKey(eldest)) {
                    continue;
                }
                hashes.remove(eldest);
            }
            hashes.put(player.getKey(), last.hash().get());
            changed = true;
        }
        return changed;
    }

    /** After a failure the next attempt waits, so that a broken disk does not fill the log. */
    private void save() {
        try {
            write();
            unsaved = false;
        } catch (IOException e) {
            LOG.warn("Cannot write {}, trying again later", file, e);
            try {
                again = worker.schedule(() -> {
                    again = null;
                    save();
                }, retry.toNanos(), TimeUnit.NANOSECONDS);
            } catch (RejectedExecutionException closing) {
                // Closing tries once more.
            }
        }
    }

    private Listing list() {
        Map<String, String> sorted = new TreeMap<>();
        hashes.forEach((player, hash) -> sorted.put(player.toString(), hash));
        JsonObject skins = new JsonObject();
        sorted.forEach(skins::addProperty);
        JsonObject root = new JsonObject();
        root.add("skins", skins);
        String json = root.toString();
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256")
                    .digest(json.getBytes(StandardCharsets.UTF_8));
            return new Listing(json, "\"" + HexFormat.of().formatHex(digest) + "\"");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-256
        }
    }

    /** Throws for anything this class would not have written. */
    private static Map<UUID, String> read(Path file) throws IOException {
        String content = new String(Files.readAllBytes(file), StandardCharsets.UTF_8);
        Map<UUID, String> read = new LinkedHashMap<>();
        for (JsonElement element
                : JsonParser.parseString(content).getAsJsonObject().getAsJsonArray("skins")) {
            JsonObject entry = element.getAsJsonObject();
            String hash = entry.get("skin").getAsString();
            if (!HASH.matcher(hash).matches()) {
                throw new IllegalArgumentException("not a skin hash");
            }
            read.put(UUID.fromString(entry.get("uuid").getAsString()), hash);
        }
        return read;
    }

    /** In the order players were seen. Written beside the file and then moved over it. */
    private void write() throws IOException {
        JsonArray skins = new JsonArray();
        hashes.forEach((player, hash) -> {
            JsonObject entry = new JsonObject();
            entry.addProperty("uuid", player.toString());
            entry.addProperty("skin", hash);
            skins.add(entry);
        });
        JsonObject root = new JsonObject();
        root.add("skins", skins);

        Path target = file.toAbsolutePath();
        Files.createDirectories(target.getParent());
        Path temporary = target.resolveSibling(target.getFileName() + ".tmp");
        try (FileChannel channel = FileChannel.open(temporary, StandardOpenOption.CREATE,
                StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
            ByteBuffer bytes = StandardCharsets.UTF_8.encode(root.toString());
            while (bytes.hasRemaining()) {
                channel.write(bytes);
            }
            channel.force(true);
        }
        Files.move(temporary, target,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }

    /** Finishes what is waiting, but gives up after a few seconds so the game server can stop. */
    @Override
    public void close() {
        synchronized (pending) {
            if (closed) {
                return;
            }
            closed = true;
            worker.execute(() -> {
                if (unsaved) {
                    try {
                        write();
                        unsaved = false;
                    } catch (IOException e) {
                        LOG.warn("Cannot write {}, new skins are lost", file, e);
                    }
                }
            });
        }
        worker.shutdown();
        try {
            if (!worker.awaitTermination(5, TimeUnit.SECONDS)) {
                LOG.warn("Stopped waiting for {} to be written", file);
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
