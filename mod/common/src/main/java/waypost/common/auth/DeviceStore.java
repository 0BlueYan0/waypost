package waypost.common.auth;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.HashMap;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Consumer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.PlayerRef;

/**
 * The paired devices, kept in one file. Only a hash of each token is stored.
 *
 * <p>Changes take the monitor of the store and write the file. Reads use an immutable snapshot, so
 * neither HTTP requests nor the game thread wait for the disk to check a device or a name.
 */
public final class DeviceStore {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");

    public record Device(String id, UUID player, String name, String tokenHash, long createdAt) {
        @Override
        public String toString() {
            return "Device[id=" + id + ", player=" + player + ", name=" + name + "]";
        }
    }

    public record Issued(String token, Device device, PlayerRef player) {
        @Override
        public String toString() {
            return "Issued[device=" + device + ", player=" + player + "]";
        }
    }

    /**
     * Never changed once published.
     *
     * @param devices  by token hash, oldest first
     * @param names    last known, of the players with a device
     * @param outdated players whose name has since been seen on someone else
     */
    private record State(LinkedHashMap<String, Device> devices, LinkedHashMap<UUID, String> names,
            Set<UUID> outdated) {
        static State empty() {
            return new State(new LinkedHashMap<>(), new LinkedHashMap<>(), new HashSet<>());
        }

        State copy() {
            return new State(new LinkedHashMap<>(devices), new LinkedHashMap<>(names),
                    new HashSet<>(outdated));
        }
    }

    private final Path file;
    private volatile State state;
    /** Names of players who may pair soon. They have no device yet, so they are not saved. */
    private final Map<UUID, String> expected = new HashMap<>();
    /**
     * Expected players whose name was seen on someone else since. Without a device there is nothing
     * in the state to mark yet, and using the code later must not give them the name back.
     */
    private final Set<UUID> overtaken = new HashSet<>();

    private final List<Consumer<Device>> revoked = new CopyOnWriteArrayList<>();

    private DeviceStore(Path file, State state) {
        this.file = file;
        this.state = state;
    }

    /**
     * A file with broken content is set aside and the store starts empty.
     *
     * @throws IOException if the file is there but cannot be read or set aside. Starting empty then
     *     would overwrite every device at the next change.
     */
    public static DeviceStore open(Path file) throws IOException {
        byte[] bytes;
        try {
            bytes = Files.readAllBytes(file);
        } catch (NoSuchFileException e) {
            return new DeviceStore(file, State.empty());
        }
        State state;
        try {
            state = parse(new String(bytes, StandardCharsets.UTF_8));
        } catch (RuntimeException e) {
            // Not the parser's message: it can quote the file, which holds the token hashes.
            Path kept = setAside(file);
            LOG.error("{} is broken and was renamed to {}. Every phone has to pair again.",
                    file, kept.getFileName());
            state = State.empty();
        }
        return new DeviceStore(file, state);
    }

    /** Renames a broken file without replacing an earlier one. */
    public static Path setAside(Path file) throws IOException {
        for (int number = 1; ; number++) {
            Path target = file.resolveSibling(file.getFileName() + ".broken-" + number);
            try {
                return Files.move(file, target);
            } catch (FileAlreadyExistsException e) {
                // An earlier broken file, which must not be lost either.
            }
        }
    }

    public Optional<Device> authenticate(String token) {
        if (token == null || token.isEmpty()) {
            return Optional.empty();
        }
        return Optional.ofNullable(state.devices().get(hash(token)));
    }

    /** The player's devices, oldest first. */
    public List<Device> list(UUID player) {
        return state.devices().values().stream().filter(d -> d.player().equals(player)).toList();
    }

    public boolean isPaired(UUID player) {
        return state.names().containsKey(player);
    }

    /** Whether the player's name was since seen on someone else. Joining the game settles it. */
    public boolean isOutdated(UUID player) {
        return state.outdated().contains(player);
    }

    /** The player with their current name, if they have a device. */
    public Optional<PlayerRef> player(UUID player) {
        return Optional.ofNullable(state.names().get(player))
                .map(name -> new PlayerRef(player, name));
    }

    /**
     * Ignores case. A player whose name was since seen on someone else is not found, even if that
     * other player has no device: a private message must not reach the previous owner of a name.
     */
    public Optional<PlayerRef> findPaired(String name) {
        PlayerRef found = null;
        for (Map.Entry<UUID, String> player : state.names().entrySet()) {
            if (!state.outdated().contains(player.getKey())
                    && player.getValue().equalsIgnoreCase(name)) {
                found = new PlayerRef(player.getKey(), player.getValue());
            }
        }
        return Optional.ofNullable(found);
    }

    /**
     * Removes one of the player's own devices, at once.
     *
     * @throws UncheckedIOException if the file cannot be written. The device is refused from now on,
     *     but comes back after a restart.
     */
    public synchronized boolean revoke(UUID player, String deviceId) {
        State next = state.copy();
        Device found = next.devices().values().stream()
                .filter(d -> d.player().equals(player) && d.id().equals(deviceId))
                .findFirst()
                .orElse(null);
        if (found == null) {
            return false;
        }
        next.devices().remove(found.tokenHash());
        if (next.devices().values().stream().noneMatch(d -> d.player().equals(player))) {
            next.names().remove(player);
            next.outdated().remove(player);
        }
        state = next;
        try {
            write(next);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        } finally {
            // The device is refused from now on even if the file could not be written.
            revoked.forEach(listener -> listener.accept(found));
        }
        return true;
    }

    /**
     * Removes the device with this token, whoever it belongs to. Only that device and the file of
     * this store know the hash.
     *
     * @throws UncheckedIOException as {@link #revoke}
     */
    public synchronized boolean revokeToken(String tokenHash) {
        Device device = state.devices().get(tokenHash);
        return device != null && revoke(device.player(), device.id());
    }

    /** Told about every device that is revoked, on the thread that revokes it. */
    public void onRevoke(Consumer<Device> listener) {
        revoked.add(listener);
    }

    /** Records the player's current name. A failure to save it is only logged. */
    public synchronized void rename(PlayerRef player) {
        expected.computeIfPresent(player.uuid(), (uuid, old) -> player.name());
        overtaken.remove(player.uuid());
        expected.forEach((other, name) -> {
            if (!other.equals(player.uuid()) && name.equalsIgnoreCase(player.name())) {
                overtaken.add(other);
            }
        });
        State next = state.copy();
        // Most logins change nothing and do not have to write the file.
        if (!receive(next, player.uuid(), player.name())) {
            return;
        }
        state = next;
        try {
            write(next);
        } catch (IOException e) {
            LOG.warn("Cannot write {}, a changed player name is lost at a restart", file, e);
        }
    }

    /**
     * Applies that the player was just seen with this name. Players without a device are not added.
     *
     * @return whether anything changed
     */
    private static boolean receive(State next, UUID player, String name) {
        boolean changed = next.outdated().remove(player);
        String old = next.names().get(player);
        if (old != null && !old.equals(name)) {
            next.names().put(player, name);
            changed = true;
        }
        for (Map.Entry<UUID, String> other : next.names().entrySet()) {
            if (!other.getKey().equals(player) && other.getValue().equalsIgnoreCase(name)) {
                changed |= next.outdated().add(other.getKey());
            }
        }
        return changed;
    }

    /** The player started pairing. A later {@link #rename} applies to the device they add. */
    synchronized void expect(PlayerRef player) {
        expected.put(player.uuid(), player.name());
        rename(player);
    }

    synchronized void forget(UUID player) {
        expected.remove(player);
        overtaken.remove(player);
    }

    /**
     * Adds a device with a new token.
     *
     * @throws UncheckedIOException if it cannot be saved. Nothing is added then.
     */
    synchronized Issued add(PlayerRef player, String deviceName, long now, SecureRandom random) {
        byte[] secret = new byte[32];
        random.nextBytes(secret);
        String token = Base64.getUrlEncoder().withoutPadding().encodeToString(secret);
        PlayerRef current =
                new PlayerRef(player.uuid(), expected.getOrDefault(player.uuid(), player.name()));
        Device device =
                new Device(newId(random), player.uuid(), deviceName, hash(token), now);
        State next = state.copy();
        next.devices().put(device.tokenHash(), device);
        next.names().put(current.uuid(), current.name());
        if (overtaken.contains(current.uuid())) {
            // Using a code is not being seen with the name: whoever took it since keeps it.
            next.outdated().add(current.uuid());
        } else {
            receive(next, current.uuid(), current.name());
        }
        try {
            write(next);
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        state = next;
        return new Issued(token, device, current);
    }

    /** Short, because players type it to revoke a device. Random, so that it is not used again. */
    private String newId(SecureRandom random) {
        byte[] bytes = new byte[4];
        String id;
        do {
            random.nextBytes(bytes);
            id = HexFormat.of().formatHex(bytes);
        } while (isTaken(id));
        return id;
    }

    private boolean isTaken(String id) {
        return state.devices().values().stream().anyMatch(d -> d.id().equals(id));
    }

    private static String hash(String token) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            return HexFormat.of().formatHex(digest.digest(token.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-256
        }
    }

    /** Written beside the file and then moved over it, so a crash leaves the old or the new one. */
    private void write(State next) throws IOException {
        JsonArray devices = new JsonArray();
        for (Device device : next.devices().values()) {
            JsonObject json = new JsonObject();
            json.addProperty("id", device.id());
            json.addProperty("player", device.player().toString());
            json.addProperty("name", device.name());
            json.addProperty("tokenHash", device.tokenHash());
            json.addProperty("createdAt", device.createdAt());
            devices.add(json);
        }
        JsonArray players = new JsonArray();
        next.names().forEach((uuid, name) -> {
            JsonObject json = new JsonObject();
            json.addProperty("uuid", uuid.toString());
            json.addProperty("name", name);
            json.addProperty("outdated", next.outdated().contains(uuid));
            players.add(json);
        });
        JsonObject root = new JsonObject();
        root.add("devices", devices);
        root.add("players", players);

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
    private static State parse(String content) {
        JsonObject root = JsonParser.parseString(content).getAsJsonObject();
        Map<UUID, String> saved = new LinkedHashMap<>();
        Set<UUID> outdated = new HashSet<>();
        for (JsonElement element : root.getAsJsonArray("players")) {
            JsonObject json = element.getAsJsonObject();
            UUID uuid = UUID.fromString(text(json, "uuid"));
            saved.put(uuid, text(json, "name"));
            if (json.get("outdated").getAsBoolean()) {
                outdated.add(uuid);
            }
        }
        State state = State.empty();
        for (JsonElement element : root.getAsJsonArray("devices")) {
            JsonObject json = element.getAsJsonObject();
            Device device = new Device(
                    text(json, "id"),
                    UUID.fromString(text(json, "player")),
                    text(json, "name"),
                    text(json, "tokenHash"),
                    json.get("createdAt").getAsLong());
            if (!saved.containsKey(device.player())) {
                throw new IllegalArgumentException("a device without its player");
            }
            state.devices().put(device.tokenHash(), device);
        }
        // Leaving out players without a device.
        saved.forEach((uuid, name) -> {
            if (state.devices().values().stream().anyMatch(d -> d.player().equals(uuid))) {
                state.names().put(uuid, name);
                if (outdated.contains(uuid)) {
                    state.outdated().add(uuid);
                }
            }
        });
        return state;
    }

    private static String text(JsonObject json, String name) {
        return json.get(name).getAsString();
    }
}
