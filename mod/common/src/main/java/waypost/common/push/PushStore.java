package waypost.common.push;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.function.Consumer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.PlayerRef;
import waypost.common.auth.DeviceStore;

/**
 * The notification settings of each device, kept in one file. The address lets anyone send to the
 * phone, so it is never logged.
 */
public final class PushStore {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");

    public record Settings(String device, UUID player, String url, String language, boolean msg,
            boolean mention, boolean follow, boolean death, boolean advancement,
            boolean quest, List<PlayerRef> followed, boolean failed) {
        /** The only way of sending so far. */
        public static final String BARK = "bark";
        /** The switches, as the protocol names them. */
        public static final List<String> KINDS =
                List.of("msg", "mention", "follow", "death", "advancement", "quest");

        public Settings {
            followed = List.copyOf(followed);
        }

        public Settings failed(boolean now) {
            return new Settings(device, player, url, language, msg, mention, follow, death,
                    advancement, quest, followed, now);
        }

        /** The settings as the protocol sends them, without the state. */
        public JsonObject toJson() {
            JsonObject json = new JsonObject();
            json.addProperty("method", BARK);
            json.addProperty("url", url);
            json.addProperty("language", language);
            json.addProperty("msg", msg);
            json.addProperty("mention", mention);
            json.addProperty("follow", follow);
            json.addProperty("death", death);
            json.addProperty("advancement", advancement);
            json.addProperty("quest", quest);
            JsonArray players = new JsonArray();
            for (PlayerRef player : followed) {
                JsonObject entry = new JsonObject();
                entry.addProperty("uuid", player.uuid().toString());
                entry.addProperty("name", player.name());
                players.add(entry);
            }
            json.add("followed", players);
            return json;
        }

        @Override
        public String toString() {
            return "Settings[device=" + device + ", failed=" + failed + "]";
        }
    }

    private final Path file;
    /** By device. Never changed once published, so that reading does not wait for the disk. */
    private volatile Map<String, Settings> devices;

    private volatile Consumer<String> saved = device -> {};

    private PushStore(Path file, Map<String, Settings> devices) {
        this.file = file;
        this.devices = devices;
    }

    /**
     * A file with broken content is set aside and the store starts empty.
     *
     * @throws IOException if the file is there but cannot be read or set aside
     */
    public static PushStore open(Path file) throws IOException {
        byte[] bytes;
        try {
            bytes = Files.readAllBytes(file);
        } catch (NoSuchFileException e) {
            return new PushStore(file, Map.of());
        }
        try {
            return new PushStore(file, parse(new String(bytes, StandardCharsets.UTF_8)));
        } catch (RuntimeException | StackOverflowError e) {
            // Not the parser's message: it can quote the file, which holds the addresses.
            Path kept = DeviceStore.setAside(file);
            LOG.error("{} is broken and was renamed to {}. Notifications have to be set up again.",
                    file, kept.getFileName());
            return new PushStore(file, Map.of());
        }
    }

    public Optional<Settings> get(String device) {
        return Optional.ofNullable(devices.get(device));
    }

    public List<Settings> all() {
        return List.copyOf(devices.values());
    }

    /** Told the id of a device after its settings are saved. */
    void onPut(Consumer<String> listener) {
        saved = listener;
    }

    /** What to save for a device, given what is saved for it now. */
    public interface Change<E extends Exception> {
        Settings apply(Optional<Settings> stored) throws E;
    }

    /** Reads and saves in one go, or a key found to be gone in between would be forgotten. */
    public synchronized <E extends Exception> void update(String device, Change<E> change)
            throws E {
        put(change.apply(get(device)));
    }

    /**
     * Also drops other devices of the player with the same address, as they are the same phone,
     * paired again.
     *
     * @throws UncheckedIOException if it cannot be saved. Nothing changes then.
     */
    public synchronized void put(Settings settings) {
        Map<String, Settings> next = new LinkedHashMap<>(devices);
        next.values().removeIf(other -> other.player().equals(settings.player())
                && other.url().equals(settings.url())
                && !other.device().equals(settings.device()));
        next.put(settings.device(), settings);
        try {
            write(next);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        devices = next;
        saved.accept(settings.device());
    }

    /** At once, even if it cannot be saved. */
    public synchronized void remove(String device) {
        if (!devices.containsKey(device)) {
            return;
        }
        Map<String, Settings> next = new LinkedHashMap<>(devices);
        next.remove(device);
        replace(next);
    }

    /** Unless the address was changed in the meantime. */
    public synchronized void markFailed(String device, String url) {
        Settings settings = devices.get(device);
        if (settings == null || settings.failed() || !settings.url().equals(url)) {
            return;
        }
        Map<String, Settings> next = new LinkedHashMap<>(devices);
        next.put(device, settings.failed(true));
        replace(next);
    }

    private void replace(Map<String, Settings> next) {
        devices = next;
        try {
            write(next);
        } catch (IOException e) {
            LOG.warn("Cannot write {}, a change of the notifications is lost at a restart", file, e);
        }
    }

    /** Written beside the file and then moved over it, so a crash leaves the old or the new one. */
    private void write(Map<String, Settings> next) throws IOException {
        JsonArray entries = new JsonArray();
        for (Settings settings : next.values()) {
            JsonObject json = settings.toJson();
            json.addProperty("device", settings.device());
            json.addProperty("player", settings.player().toString());
            json.addProperty("failed", settings.failed());
            entries.add(json);
        }
        JsonObject root = new JsonObject();
        root.add("devices", entries);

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

    /** Throws a runtime exception for anything this class would not have written. */
    private static Map<String, Settings> parse(String content) {
        Map<String, Settings> read = new LinkedHashMap<>();
        for (JsonElement element
                : JsonParser.parseString(content).getAsJsonObject().getAsJsonArray("devices")) {
            JsonObject json = element.getAsJsonObject();
            // A way of sending from a newer version is not this version's to use.
            if (!Settings.BARK.equals(json.get("method").getAsString())) {
                continue;
            }
            List<PlayerRef> followed = new ArrayList<>();
            for (JsonElement player : json.getAsJsonArray("followed")) {
                followed.add(new PlayerRef(
                        UUID.fromString(player.getAsJsonObject().get("uuid").getAsString()),
                        player.getAsJsonObject().get("name").getAsString()));
            }
            Settings settings = new Settings(
                    json.get("device").getAsString(),
                    UUID.fromString(json.get("player").getAsString()),
                    BarkClient.address(json.get("url").getAsString()).orElseThrow(),
                    json.get("language").getAsString(),
                    json.get("msg").getAsBoolean(),
                    json.get("mention").getAsBoolean(),
                    json.get("follow").getAsBoolean(),
                    json.get("death").getAsBoolean(),
                    json.get("advancement").getAsBoolean(),
                    // Files from before there were quests do not have it.
                    json.has("quest") && json.get("quest").getAsBoolean(),
                    followed,
                    json.get("failed").getAsBoolean());
            read.put(settings.device(), settings);
        }
        return read;
    }
}
