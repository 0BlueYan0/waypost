package waypost.common;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayInputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;
import java.util.zip.GZIPInputStream;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The web server of BlueMap on the same machine: connections to it, and which maps it has and who is
 * on them.
 *
 * <p>What it answers is kept for a while, and many phones that ask at once share one round of
 * requests.
 */
public final class BlueMap implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final Duration MAPS_AGE = Duration.ofSeconds(60);
    /** For a list that lacks a map which could not be read, so that it soon comes back. */
    private static final Duration PARTIAL_AGE = Duration.ofSeconds(5);
    private static final Duration PLAYERS_AGE = Duration.ofSeconds(1);
    /** For all the files of one answer together. {@link #stillThere} takes as long again. */
    private static final Duration BUDGET = Duration.ofSeconds(3);
    private static final int MAX_FILE = 1024 * 1024;
    /** Enough for almost every file, so that the largest is not set aside for each of them. */
    private static final int FIRST_BUFFER = 16 * 1024;
    /** For how long the players of a map are told of while there is no time to ask it again. */
    private static final Duration PLAYERS_KEPT = Duration.ofSeconds(15);
    /** A read that ends this close to the end of the time was cut off by it. */
    private static final long LATE_NANOS = Duration.ofMillis(20).toNanos();
    private static final int MAX_MAPS = 200;
    private static final int MAX_PLAYERS = 500;
    private static final int MAX_NAME = 128;
    /** What may be part of an address. BlueMap makes ids from the names of worlds and dimensions. */
    private static final Pattern ID = Pattern.compile("[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}");
    private static final Pattern ROOT = Pattern.compile("[A-Za-z0-9_-][A-Za-z0-9_./-]{0,127}");

    private record Maps(JsonArray list, List<String> ids, String liveRoot) {}

    /** The players a map had, when it was asked and in which answer. */
    private record Asked(long at, long round, List<JsonObject> players) {}

    /** BlueMap did not answer at all, unlike an answer that cannot be used. */
    private static final class Unanswered extends IOException {
        private static final long serialVersionUID = 1;

        Unanswered(String message) {
            super(message);
        }
    }

    private final String url;
    private final Clock clock;
    private final long budgetNanos;
    private final Set<HttpURLConnection> open = ConcurrentHashMap.newKeySet();
    private volatile boolean closed;
    /** Ends what takes too long, also while headers trickle in, which no time limit notices. */
    private final ScheduledThreadPoolExecutor watchdog = new ScheduledThreadPoolExecutor(
            1, task -> daemon(task, "waypost-map-watch"));

    /*
     * A slow BlueMap cannot be asked about every map in one answer. Both of these are in the order
     * in which the maps had their turn, so that the next answer goes on where this one stopped.
     */
    /** The name of each map, or null if it could never be read. */
    private final LinkedHashMap<String, String> names = new LinkedHashMap<>();
    private final LinkedHashMap<String, Asked> asked = new LinkedHashMap<>();
    private long round;

    private Maps maps;
    private Duration mapsAge;
    private long mapsSince;
    /** Null while there is no map. */
    private String listing;
    private long listingSince;
    private boolean listed;

    /** @param url without a trailing slash; empty if the map is turned off */
    public BlueMap(String url, Clock clock) {
        this(url, clock, BUDGET);
    }

    /** @param budget for all the files of one answer together, which tests make shorter */
    public BlueMap(String url, Clock clock, Duration budget) {
        this.url = url;
        this.clock = clock;
        this.budgetNanos = budget.toNanos();
        watchdog.setRemoveOnCancelPolicy(true);
    }

    public boolean isEnabled() {
        return !url.isEmpty();
    }

    /**
     * A request that is not yet sent. Pass it to {@link #done} afterwards.
     *
     * @param path below the address of BlueMap, already checked and encoded, with its query
     */
    public HttpURLConnection open(String path, Duration connect, Duration read) throws IOException {
        if (!isEnabled()) {
            throw new IOException("The map is turned off");
        }
        HttpURLConnection connection = (HttpURLConnection)
                URI.create(url + "/" + path).toURL().openConnection(Proxy.NO_PROXY);
        connection.setInstanceFollowRedirects(false);
        connection.setUseCaches(false);
        connection.setConnectTimeout(millis(connect));
        connection.setReadTimeout(millis(read));
        open.add(connection);
        if (closed) {
            done(connection);
            throw new IOException("Closed");
        }
        return connection;
    }

    /** 0 would mean no time limit at all. */
    private static int millis(Duration time) {
        return (int) Math.max(1, time.toMillis());
    }

    public void done(HttpURLConnection connection) {
        open.remove(connection);
    }

    /**
     * Ends the requests that are on their way. Called on the game thread, so it does not wait for
     * that: a connection whose content is being read ends only once the read returns.
     */
    @Override
    public void close() {
        closed = true;
        watchdog.shutdownNow();
        open.forEach(BlueMap::disconnectAside);
    }

    /** Disconnecting can wait for a read, so it has a thread that may wait. */
    private static void disconnectAside(HttpURLConnection connection) {
        daemon(connection::disconnect, "waypost-map-close").start();
    }

    private static Thread daemon(Runnable task, String name) {
        Thread thread = new Thread(task, name);
        thread.setDaemon(true);
        return thread;
    }

    /** The body of {@code GET /api/v1/map}, or nothing if there is no map. */
    public synchronized Optional<String> listing() {
        if (!isEnabled()) {
            return Optional.empty();
        }
        long now = clock.millis();
        if (!listed || isOld(listingSince, PLAYERS_AGE, now)) {
            listing = fetch();
            // Also when there is none, so that those who waited do not each try again.
            listingSince = clock.millis();
            listed = true;
        }
        return Optional.ofNullable(listing);
    }

    /** A time ahead of now means that the clock was set back. */
    private static boolean isOld(long since, Duration age, long now) {
        return now - since >= age.toMillis() || since > now;
    }

    private String fetch() {
        long end = System.nanoTime() + budgetNanos;
        long now = clock.millis();
        boolean listRead = maps == null || isOld(mapsSince, mapsAge, now);
        if (listRead) {
            maps = null;
            try {
                readMaps(end);
                mapsSince = now;
            } catch (IOException | RuntimeException e) {
                LOG.debug("Cannot read the maps of BlueMap: {}", e.toString());
                forget();
                return null;
            }
            if (maps == null) {
                return null;
            }
        }
        // Silence about the players says nothing if BlueMap has just told the list, or still does.
        if (!askPlayers(end, !listRead) && !listRead && !stillThere()) {
            // BlueMap is gone. The maps may be other ones when it comes back.
            forget();
            return null;
        }
        JsonObject response = new JsonObject();
        response.add("maps", maps.list());
        response.add("players", players());
        return response.toString();
    }

    /** With time of its own, as files that are not answered can use up all of it. */
    private boolean stillThere() {
        try {
            json("settings.json", System.nanoTime() + budgetNanos);
            return true;
        } catch (IOException | RuntimeException e) {
            LOG.debug("BlueMap is gone: {}", e.toString());
            return false;
        }
    }

    private void forget() {
        maps = null;
        names.clear();
        asked.clear();
    }

    /** Those which never had a turn, then the others with the longest ago first. */
    private static List<String> inTurn(List<String> ids, Map<String, ?> had) {
        had.keySet().retainAll(ids);
        List<String> turn = new ArrayList<>(ids);
        turn.removeAll(had.keySet());
        turn.addAll(had.keySet());
        return turn;
    }

    /**
     * Whether a file that could not be read keeps its turn, as the others took the time. One which
     * had all of it does not, or a file that never ends would be the only one read.
     */
    private static boolean keepsTurn(boolean first, long end) {
        return !first && end - System.nanoTime() < LATE_NANOS;
    }

    private void readMaps(long end) throws IOException {
        JsonObject settings = json("settings.json", end);
        String mapRoot = root(settings, "mapDataRoot");
        String liveRoot = root(settings, "liveDataRoot");
        Set<String> found = new LinkedHashSet<>();
        for (JsonElement element : settings.getAsJsonArray("maps")) {
            String id = string(element);
            if (found.size() < MAX_MAPS && id != null && ID.matcher(id).matches()
                    && !id.contains("..")) {
                found.add(id);
            }
        }
        boolean first = true;
        for (String id : inTurn(List.copyOf(found), names)) {
            if (System.nanoTime() - end >= 0) {
                break;
            }
            String name = null;
            try {
                String read = string(json(mapRoot + "/" + id + "/settings.json", end).get("name"));
                name = read == null || read.isBlank() || read.length() > MAX_NAME ? id : read;
            } catch (IOException | RuntimeException e) {
                LOG.debug("Cannot read the settings of the map {}: {}", id, e.toString());
                if (keepsTurn(first, end)) {
                    break;
                }
            }
            first = false;
            // To the back. A name read before stays if it cannot be read now.
            String before = names.remove(id);
            names.put(id, name != null ? name : before);
        }
        JsonArray list = new JsonArray();
        List<String> ids = new ArrayList<>();
        for (String id : found) {
            String name = names.get(id);
            if (name != null) {
                JsonObject map = new JsonObject();
                map.addProperty("id", id);
                map.addProperty("name", name);
                list.add(map);
                ids.add(id);
            }
        }
        if (!ids.isEmpty()) {
            maps = new Maps(list, ids, liveRoot);
            mapsAge = ids.size() == found.size() ? MAPS_AGE : PARTIAL_AGE;
        }
    }

    /** A folder below the address of BlueMap. Versions before 5.7 do not name it. */
    private static String root(JsonObject settings, String key) throws IOException {
        JsonElement element = settings.get(key);
        if (element == null) {
            return "maps";
        }
        String root = string(element);
        if (root != null) {
            root = root.replaceFirst("^\\./", "").replaceAll("/+$", "");
        }
        if (root == null || !ROOT.matcher(root).matches()
                || root.contains("..") || root.contains("//")) {
            throw new IOException("Unusable " + key);
        }
        return root;
    }

    /**
     * Asks as many maps as there is time for. False if BlueMap answered for none of them.
     *
     * @param wholeTime false if the list was read just before, which took part of the time
     */
    private boolean askPlayers(long end, boolean wholeTime) {
        round++;
        boolean answered = false;
        boolean first = wholeTime;
        for (String id : inTurn(maps.ids(), asked)) {
            if (System.nanoTime() - end >= 0) {
                break;
            }
            List<JsonObject> players = new ArrayList<>();
            try {
                JsonElement list = json(maps.liveRoot() + "/" + id + "/live/players.json", end)
                        .get("players");
                answered = true;
                // Empty just after BlueMap has started.
                if (list != null) {
                    for (JsonElement element : list.getAsJsonArray()) {
                        JsonObject player = player(element, id);
                        if (player != null && players.size() < MAX_PLAYERS) {
                            players.add(player);
                        }
                    }
                }
            } catch (IOException | RuntimeException e) {
                LOG.debug("Cannot read the players of the map {}: {}", id, e.toString());
                answered |= !(e instanceof Unanswered);
                if (keepsTurn(first, end)) {
                    break;
                }
            }
            first = false;
            asked.remove(id);
            asked.put(id, new Asked(clock.millis(), round, players));
        }
        return answered;
    }

    /** A player who is told of by two maps is on the one which was asked later. */
    private JsonArray players() {
        long now = clock.millis();
        Map<String, JsonObject> players = new LinkedHashMap<>();
        Map<String, Long> rounds = new HashMap<>();
        for (String id : maps.ids()) {
            Asked map = asked.get(id);
            if (map == null || isOld(map.at(), PLAYERS_KEPT, now)) {
                continue;
            }
            for (JsonObject player : map.players()) {
                String uuid = player.get("uuid").getAsString();
                if (map.round() > rounds.getOrDefault(uuid, 0L)) {
                    players.put(uuid, player);
                    rounds.put(uuid, map.round());
                }
            }
        }
        JsonArray list = new JsonArray();
        players.values().stream().limit(MAX_PLAYERS).forEach(list::add);
        return list;
    }

    /** Null unless the player is on this map and everything about them can be used. */
    private static JsonObject player(JsonElement element, String map) {
        try {
            JsonObject from = element.getAsJsonObject();
            JsonElement foreign = from.get("foreign");
            String uuid = string(from.get("uuid"));
            String name = string(from.get("name"));
            if (foreign == null || foreign.getAsBoolean() || uuid == null || name == null
                    || name.isEmpty() || name.length() > MAX_NAME) {
                return null;
            }
            JsonObject player = new JsonObject();
            player.addProperty("uuid", UUID.fromString(uuid).toString());
            player.addProperty("name", name);
            player.addProperty("map", map);
            JsonObject position = from.getAsJsonObject("position");
            for (String axis : List.of("x", "y", "z")) {
                double value = position.get(axis).getAsDouble();
                if (!Double.isFinite(value)) {
                    return null;
                }
                player.addProperty(axis, value);
            }
            return player;
        } catch (RuntimeException e) {
            return null;
        }
    }

    private static String string(JsonElement element) {
        return element != null && element.isJsonPrimitive()
                && element.getAsJsonPrimitive().isString() ? element.getAsString() : null;
    }

    private JsonObject json(String path, long end) throws IOException {
        Duration left = Duration.ofNanos(end - System.nanoTime());
        if (left.isNegative() || left.isZero()) {
            throw new Unanswered("BlueMap takes too long");
        }
        HttpURLConnection connection = open(path,
                min(left, Duration.ofSeconds(1)), min(left, Duration.ofSeconds(2)));
        boolean complete = false;
        ScheduledFuture<?> alarm = null;
        try {
            alarm = watchdog.schedule(
                    () -> disconnectAside(connection), left.toNanos(), TimeUnit.NANOSECONDS);
            int status;
            try {
                status = connection.getResponseCode();
            } catch (IOException | RuntimeException e) {
                throw new Unanswered(e.toString());
            }
            if (status != 200) {
                throw new IOException("BlueMap answered " + status);
            }
            byte[] bytes;
            try (InputStream in = connection.getInputStream()) {
                bytes = readFile(in, end);
            }
            // The files are stored compressed, which not every web server says.
            if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == (byte) 0x8b) {
                try (InputStream in = new GZIPInputStream(new ByteArrayInputStream(bytes))) {
                    bytes = readFile(in, end);
                }
            }
            JsonObject json = JsonParser.parseString(new String(bytes, StandardCharsets.UTF_8))
                    .getAsJsonObject();
            complete = true;
            return json;
        } finally {
            if (alarm != null) {
                alarm.cancel(false);
            }
            if (!complete) {
                connection.disconnect();
            }
            done(connection);
        }
    }

    private static Duration min(Duration a, Duration b) {
        return a.compareTo(b) < 0 ? a : b;
    }

    private static byte[] readFile(InputStream in, long end) throws IOException {
        byte[] bytes = new byte[FIRST_BUFFER];
        int length = 0;
        while (length <= MAX_FILE) {
            if (length == bytes.length) {
                bytes = Arrays.copyOf(bytes, Math.min(length * 2, MAX_FILE + 1));
            }
            int read = in.read(bytes, length, bytes.length - length);
            if (read < 0) {
                return Arrays.copyOf(bytes, length);
            }
            length += read;
            if (System.nanoTime() - end > 0) {
                throw new IOException("BlueMap takes too long");
            }
        }
        throw new IOException("A file of BlueMap is too large");
    }
}
