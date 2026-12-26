package waypost.common.http;

import com.google.gson.JsonArray;
import com.google.gson.Gson;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.TypeAdapter;
import com.google.gson.stream.JsonReader;
import com.google.gson.stream.JsonToken;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.io.StringReader;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.URLEncoder;
import java.nio.channels.ServerSocketChannel;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.Semaphore;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.BlueMap;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.GameBridge;
import waypost.common.Json;
import waypost.common.PlayerRef;
import waypost.common.WaypostConfig;
import waypost.common.WaypostCore;
import waypost.common.auth.DeviceStore;
import waypost.common.auth.PairingService;
import waypost.common.auth.RateLimiter;
import waypost.common.push.BarkClient;
import waypost.common.push.PushStore;
import waypost.common.push.Pusher;
import waypost.common.store.EventStore;
import waypost.common.store.Skins;

/**
 * The HTTP API of {@code protocol/README.md}, on the server built into Java.
 *
 * <p>Ordinary requests share a few threads. That server has no time limits of its own that would not
 * change them for the whole game server, so a thread stuck on a slow client is interrupted here,
 * which closes its connection. Every event stream has a thread of its own, see {@link StreamHub},
 * and everything about the web map has its own few, see {@link MapRelay}.
 */
public final class WaypostServer {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int THREADS = 8;
    private static final int WAITING_REQUESTS = 64;
    private static final int MAX_BODY = 16 * 1024;

    /** Deeper than any request of the protocol. */
    private static final int MAX_DEPTH = 32;
    private static final TypeAdapter<JsonElement> JSON = new Gson().getAdapter(JsonElement.class);

    private static final int MAX_TEXT = 256;
    private static final int MAX_DEVICE_NAME = 64;
    private static final int DEFAULT_LIMIT = 50;
    private static final int MAX_LIMIT = 200;
    private static final int MAX_FOLLOWED = 50;
    private static final Set<String> LANGUAGES = Set.of("zh-Hant", "en");
    private static final Pattern TOKEN_HASH = Pattern.compile("[0-9a-f]{64}");
    private static final String PAIRING = "pairing";
    private static final String MAP_COOKIE = "waypost_map";
    private static final String NO_DELAY = "sun.net.httpserver.nodelay";
    /**
     * Map files are large, so a phone only has to keep taking them within the time of a request. This
     * many times that is the most a request of the map can take.
     */
    private static final int MAP_TIME = 30;

    /**
     * Intervals and limits, which tests shorten.
     *
     * @param ping           between pings and between checks that a stream is still allowed
     * @param requestTimeout for receiving a request, and again for sending the response
     * @param streamDrain    how long closing waits for streams to send their last events
     * @param streamQueue    events a stream may have waiting before it is dropped
     */
    public record Tuning(Clock clock, Duration ping, Duration requestTimeout, Duration streamDrain,
            Duration cleanupPeriod, Runnable beforeCleanup, int streamQueue) {
        public static final Tuning DEFAULT = new Tuning(Clock.systemUTC(), Duration.ofSeconds(15),
                Duration.ofSeconds(10), Duration.ofSeconds(2), Duration.ofDays(1), () -> {}, 1000);
    }

    /** What the pairing page shows. */
    public record PairView(String playerName, String code) {
        @Override
        public String toString() {
            return "PairView[playerName=" + playerName + "]";
        }
    }

    /** Called before each part of a map file is sent. */
    interface Progress {
        void check() throws IOException;
    }

    /** What answers a request. */
    private interface Answer {
        void run() throws IOException, Refusal;
    }

    /** An answer that is an error of the protocol. */
    private static final class Refusal extends Exception {
        final int status;
        final String code;
        /** For the {@code Retry-After} header. 0 leaves it out, as no time is known. */
        final long retryAfter;

        Refusal(int status, String code) {
            this(status, code, 0);
        }

        Refusal(int status, String code, long retryAfter) {
            super(code, null, false, false);
            this.status = status;
            this.code = code;
            this.retryAfter = retryAfter;
        }
    }

    private final WaypostCore core;
    private final WaypostConfig config;
    private final GameBridge game;
    private final UUID serverId;
    private final EventStore events;
    private final DeviceStore devices;
    private final PairingService pairing;
    private final Function<String, Optional<PairView>> pairViews;
    private final Tuning tuning;
    /** The path of the public address, which a reverse proxy may or may not remove. */
    private final String prefix;
    private final RateLimiter messages;
    private final RateLimiter pairFailures;
    private final RateLimiter pushTests;
    private final Object pairLock = new Object();

    /** How many requests may be waiting for the body of a pairing at once. */
    private final Semaphore pairReaders = new Semaphore(4);
    /** How many threads may wait for a body that was already refused. */
    private final Semaphore lingering = new Semaphore(2);
    private final HttpServer http;
    private final ScheduledThreadPoolExecutor timer;
    private final ThreadPoolExecutor requests;
    private final ThreadLocal<Deadline> deadlines = new ThreadLocal<>();
    private final StreamHub streams;
    private final BlueMap blueMap;
    private final MapRelay maps;
    private final MapSessions mapSessions;
    private volatile boolean closing;

    /** Binds the address. No request is answered before {@link #start}. */
    public WaypostServer(WaypostCore core, WaypostConfig config, GameBridge game, UUID serverId,
            EventStore events, PairingService pairing,
            Function<String, Optional<PairView>> pairViews, Tuning tuning) throws IOException {
        this.core = core;
        this.config = config;
        this.game = game;
        this.serverId = serverId;
        this.events = events;
        this.devices = core.devices();
        this.pairing = pairing;
        this.pairViews = pairViews;
        this.tuning = tuning;
        this.prefix = pathOf(config.publicUrl());
        this.messages = new RateLimiter(5, Duration.ofSeconds(10), tuning.clock());
        this.pairFailures = new RateLimiter(10, Duration.ofMinutes(1), tuning.clock());
        this.pushTests = new RateLimiter(5, Duration.ofMinutes(1), tuning.clock());
        this.http = bind(config.bind(), config.port());
        this.timer = new ScheduledThreadPoolExecutor(1, threads("waypost-timer"));
        timer.setRemoveOnCancelPolicy(true);
        this.requests = new ThreadPoolExecutor(THREADS, THREADS, 30, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(WAITING_REQUESTS), threads("waypost-http"));
        requests.allowCoreThreadTimeOut(true);
        this.streams = new StreamHub(events, tuning.ping(), tuning.streamQueue());
        this.blueMap = new BlueMap(config.bluemapUrl(), tuning.clock());
        this.maps = new MapRelay(blueMap, threads("waypost-map"));
        this.mapSessions = new MapSessions(tuning.clock());
        http.createContext("/", this::handle);
        // A full queue makes this throw, and the server then closes that connection.
        http.setExecutor(task -> requests.execute(() -> runWithDeadline(task)));
    }

    private static HttpServer bind(String host, int port) throws IOException {
        InetSocketAddress address = new InetSocketAddress(host, port);
        if (address.isUnresolved()) {
            throw new IOException("Cannot resolve the bind address " + host);
        }
        // HttpServer leaves resources open when binding fails, so find out without it first.
        try (ServerSocketChannel probe = ServerSocketChannel.open()) {
            probe.bind(address);
        }
        // Without this every answer on a connection that is used again takes about 50 ms longer on
        // Linux, and reverse proxies use theirs again. Java reads it once, when its server is first
        // used, so it has no effect if another mod was first.
        if (System.getProperty(NO_DELAY) == null) {
            System.setProperty(NO_DELAY, "true");
        }
        return HttpServer.create(address, 0);
    }

    private static String pathOf(String publicUrl) {
        try {
            String path = new URI(publicUrl).getRawPath();
            return path == null ? "" : path.replaceAll("/+$", "");
        } catch (URISyntaxException e) {
            return "";
        }
    }

    private static ThreadFactory threads(String name) {
        return task -> {
            Thread thread = new Thread(task, name);
            thread.setDaemon(true);
            return thread;
        };
    }

    public void start() {
        // The server's own thread is a daemon only if the thread that starts it is one.
        Thread starter = threads("waypost-start").newThread(http::start);
        starter.start();
        boolean interrupted = false;
        while (starter.isAlive()) {
            try {
                starter.join();
            } catch (InterruptedException e) {
                interrupted = true;
            }
        }
        if (interrupted) {
            Thread.currentThread().interrupt();
        }
        long period = tuning.ping().toNanos();
        timer.scheduleAtFixedRate(streams::check, period, period, TimeUnit.NANOSECONDS);
    }

    public int port() {
        return http.getAddress().getPort();
    }

    /** Sends a stored event to the streams that may see it. */
    public void publish(Event event) {
        streams.publish(event);
    }

    /** Refuses new connections and leaves the open ones, so the last events can still be sent. */
    public void stopAccepting() {
        closing = true;
        // stop() closes the listening socket at once and then waits, which close() cuts short.
        threads("waypost-stop").newThread(() -> http.stop(10)).start();
    }

    public void close() {
        closing = true;
        streams.shutdown(tuning.streamDrain());
        http.stop(0);
        maps.close();
        requests.shutdown();
        try {
            if (!requests.awaitTermination(1, TimeUnit.SECONDS)) {
                requests.shutdownNow();
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        // Last, so that requests still being answered keep their time limit.
        timer.shutdownNow();
    }

    /** Interrupts the request thread if it is still on the network when the time is up. */
    private final class Deadline {
        private final Thread thread = Thread.currentThread();
        private ScheduledFuture<?> alarm;
        private int generation;
        /** Set once the whole request body has arrived, so closing has nothing to wait for. */
        private boolean bodyRead;

        void arm() {
            arm(tuning.requestTimeout());
        }

        synchronized void arm(Duration limit) {
            disarm();
            int armed = ++generation;
            try {
                alarm = timer.schedule(
                        () -> fire(armed), limit.toNanos(), TimeUnit.NANOSECONDS);
            } catch (RejectedExecutionException e) {
                // The server has stopped and closed the connection, nothing can block any more.
            }
        }

        private synchronized void fire(int armed) {
            if (armed == generation) {
                thread.interrupt();
            }
        }

        /** Also clears an interrupt that came too late to stop anything. */
        synchronized void disarm() {
            generation++;
            if (alarm != null) {
                alarm.cancel(false);
                alarm = null;
                Thread.interrupted();
            }
        }
    }

    /** The task reads the headers and then calls {@link #handle}. */
    private void runWithDeadline(Runnable task) {
        Deadline deadline = new Deadline();
        deadlines.set(deadline);
        try {
            deadline.arm();
            task.run();
        } finally {
            deadline.disarm();
            deadlines.remove();
        }
    }

    private void handle(HttpExchange exchange) {
        if (closing) {
            exchange.close();
            return;
        }
        // For the log, which must not quote a path that is not known.
        String[] route = {"a request"};
        answer(exchange, route, () -> {
            String path = stripPrefix(exchange.getRequestURI().getRawPath());
            if (path.startsWith("/map/")) {
                route[0] = "the map";
                mapFile(exchange, path.substring("/map/".length()));
                return;
            }
            String link = path.startsWith("/pair/") ? path.substring("/pair/".length()) : "";
            if (!link.isEmpty() && link.indexOf('/') < 0) {
                route[0] = "the pairing page";
                require(exchange, "GET");
                page(exchange, link);
                return;
            }
            route[0] = path;
            switch (path) {
                case "/api/v1/pair" -> {
                    require(exchange, "POST");
                    pair(exchange);
                }
                case "/api/v1/status" -> {
                    require(exchange, "GET");
                    status(exchange);
                }
                case "/api/v1/events" -> {
                    require(exchange, "GET");
                    events(exchange);
                }
                case "/api/v1/stream" -> {
                    require(exchange, "GET");
                    stream(exchange);
                }
                case "/api/v1/chat" -> {
                    require(exchange, "POST");
                    chat(exchange);
                }
                case "/api/v1/msg" -> {
                    require(exchange, "POST");
                    msg(exchange);
                }
                case "/api/v1/skins" -> {
                    require(exchange, "GET");
                    skins(exchange);
                }
                case "/api/v1/map" -> {
                    require(exchange, "GET");
                    map(exchange);
                }
                case "/api/v1/map/session" -> {
                    require(exchange, "POST");
                    mapSession(exchange);
                }
                case "/api/v1/push" -> {
                    switch (exchange.getRequestMethod()) {
                        case "GET" -> push(exchange);
                        case "PUT" -> setPush(exchange);
                        case "DELETE" -> deletePush(exchange);
                        default -> throw new Refusal(405, "method_not_allowed");
                    }
                }
                case "/api/v1/push/test" -> {
                    require(exchange, "POST");
                    testPush(exchange);
                }
                case "/api/v1/device" -> {
                    require(exchange, "DELETE");
                    deleteDevice(exchange);
                }
                case "/api/v1/device/revoke" -> {
                    require(exchange, "POST");
                    revokeDevice(exchange);
                }
                default -> {
                    // Not the path as given: a mistyped pairing page would put its link in the log.
                    route[0] = "an unknown path";
                    throw new Refusal(404, "not_found");
                }
            }
        });
    }

    private void answer(HttpExchange exchange, String[] route, Answer answer) {
        try {
            answer.run();
        } catch (Refusal refusal) {
            fail(exchange, refusal.status, refusal.code, refusal.retryAfter);
        } catch (IOException e) {
            // The client went away or was too slow.
            LOG.debug("Lost the connection during {}", route[0]);
            exchange.close();
        } catch (Throwable e) {
            LOG.error("Cannot answer {}", route[0], withoutMessages(e, 0));
            fail(exchange, 500, "internal", 0);
        }
    }

    /** Exception messages can quote what was sent, including tokens and private messages. */
    static Throwable withoutMessages(Throwable e, int depth) {
        Throwable copy = new Throwable(e.getClass().getName());
        copy.setStackTrace(e.getStackTrace());
        if (e.getCause() != null && e.getCause() != e && depth < 5) {
            copy.initCause(withoutMessages(e.getCause(), depth + 1));
        }
        return copy;
    }

    private void fail(HttpExchange exchange, int status, String code, long retryAfter) {
        try {
            // Nothing can be said any more once the headers are out.
            if (exchange.getResponseCode() == -1) {
                JsonObject body = new JsonObject();
                body.addProperty("error", code);
                if (retryAfter > 0) {
                    exchange.getResponseHeaders().set("Retry-After", Long.toString(retryAfter));
                }
                sendJson(exchange, status, body.toString());
            }
        } catch (IOException e) {
            LOG.debug("Cannot send an error to a client");
        } finally {
            exchange.close();
        }
    }

    private String stripPrefix(String path) {
        if (path == null) {
            return "";
        }
        if (!prefix.isEmpty()
                && (path.startsWith(prefix + "/api/v1/") || path.startsWith(prefix + "/pair/")
                        || path.startsWith(prefix + "/map/"))) {
            return path.substring(prefix.length());
        }
        return path;
    }

    private static void require(HttpExchange exchange, String method) throws Refusal {
        if (!exchange.getRequestMethod().equals(method)) {
            throw new Refusal(405, "method_not_allowed");
        }
    }

    private void page(HttpExchange exchange, String link) throws IOException {
        deadlines.get().disarm();
        String language = exchange.getRequestHeaders().getFirst("Accept-Language");
        boolean chinese = language != null && language.trim().regionMatches(true, 0, "zh", 0, 2);
        Optional<PairView> view = pairViews.apply(link);
        String html;
        if (view.isPresent()) {
            String uri = "waypost://pair?u="
                    + URLEncoder.encode(config.publicUrl(), StandardCharsets.UTF_8)
                    + "&c=" + view.get().code();
            html = PairPage.render(
                    game.serverName(), view.get().playerName(), view.get().code(), uri, chinese);
        } else {
            html = PairPage.gone(chinese);
        }
        exchange.getResponseHeaders().set("Referrer-Policy", "no-referrer");
        exchange.getResponseHeaders().set("X-Content-Type-Options", "nosniff");
        exchange.getResponseHeaders().set("Content-Security-Policy", PairPage.CONTENT_SECURITY_POLICY);
        send(exchange, view.isPresent() ? 200 : 410, "text/html; charset=utf-8", html);
    }

    private void pair(HttpExchange exchange) throws IOException, Refusal {
        // Needs no token, so strangers must not be able to take every thread with it.
        if (!pairReaders.tryAcquire()) {
            throw new Refusal(429, "rate_limited");
        }
        JsonObject body;
        try {
            body = body(exchange);
        } finally {
            pairReaders.release();
        }
        String code = string(body, "code");
        String name = clean(string(body, "deviceName"));
        if (name.isEmpty() || name.length() > MAX_DEVICE_NAME) {
            throw new Refusal(400, "bad_request");
        }
        Optional<DeviceStore.Issued> issued;
        // One lock around all three, or many guesses at once would all pass the first check.
        synchronized (pairLock) {
            if (!pairFailures.canAcquire(PAIRING)) {
                throw new Refusal(429, "rate_limited", pairFailures.secondsUntilFree(PAIRING));
            }
            issued = pairing.claim(code, name);
            if (issued.isEmpty()) {
                pairFailures.tryAcquire(PAIRING);
                throw new Refusal(410, "code_expired");
            }
        }
        JsonObject response = new JsonObject();
        response.addProperty("token", issued.get().token());
        response.add("player", player(issued.get().player()));
        response.add("server", server());
        sendJson(exchange, 200, response.toString());
    }

    private void status(HttpExchange exchange) throws IOException, Refusal {
        authenticate(exchange);
        deadlines.get().disarm();
        JsonArray online = new JsonArray();
        game.onlinePlayers().forEach(p -> online.add(player(p)));
        JsonObject response = new JsonObject();
        response.add("server", server());
        response.add("online", online);
        sendJson(exchange, 200, response.toString());
    }

    private void events(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        deadlines.get().disarm();
        long before = number(exchange, "before", Long.MAX_VALUE);
        long limit = number(exchange, "limit", DEFAULT_LIMIT);
        if (limit < 1 || limit > MAX_LIMIT) {
            throw new Refusal(400, "bad_request");
        }
        List<String> found = events.before(before, device.player(), (int) limit).stream()
                .map(Json::write)
                .toList();
        sendJson(exchange, 200, "{\"events\":[" + String.join(",", found) + "]}");
    }

    private void stream(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        long after = number(exchange, "after", 0);
        String token = token(exchange);
        // Subscribed before the stored events are read, so that none falls between the two.
        StreamHub.Stream stream = streams.subscribe(device.player(),
                () -> devices.authenticate(token).isPresent() && game.isAllowed(device.player()));
        if (stream == null) {
            throw new Refusal(429, "rate_limited");
        }
        boolean started = false;
        try {
            exchange.getResponseHeaders().set("Content-Type", "text/event-stream; charset=utf-8");
            exchange.getResponseHeaders().set("Cache-Control", "no-store");
            exchange.getResponseHeaders().set("X-Accel-Buffering", "no");
            // Otherwise the server keeps the connection of a dropped stream in its lists.
            exchange.getResponseHeaders().set("Connection", "close");
            exchange.sendResponseHeaders(200, 0);
            // The stream's thread owns the exchange from here on.
            deadlines.get().disarm();
            stream.start(exchange, after);
            started = true;
        } finally {
            if (!started) {
                stream.discard();
                exchange.close();
            }
        }
    }

    private void chat(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        String text = text(body(exchange));
        PlayerRef sender = sender(device);
        countMessage(device);
        game.broadcastChat(sender, text);
        core.record(new Event(0, tuning.clock().millis(), EventType.CHAT, sender, null, text,
                null, null, "app"));
        sendEmpty(exchange, 202);
    }

    private void msg(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        JsonObject body = body(exchange);
        String to = string(body, "to");
        String text = text(body);
        PlayerRef sender = sender(device);
        if (to.isEmpty() || to.equalsIgnoreCase(sender.name())) {
            throw new Refusal(400, "bad_request");
        }
        countMessage(device);
        Optional<PlayerRef> online = game.onlinePlayers().stream()
                .filter(p -> p.name().equalsIgnoreCase(to))
                .findFirst();
        Optional<PlayerRef> target = online.isPresent() ? online : devices.findPaired(to);
        if (target.isEmpty()) {
            throw new Refusal(404, "unknown_player");
        }
        if (target.get().uuid().equals(sender.uuid())) {
            throw new Refusal(400, "bad_request");
        }
        if (online.isPresent()) {
            game.deliverMsg(sender, target.get(), text);
        }
        core.recordMsg(sender, target.get(), text, "app");
        sendEmpty(exchange, 202);
    }

    private void skins(HttpExchange exchange) throws IOException, Refusal {
        authenticate(exchange);
        deadlines.get().disarm();
        Skins.Listing listing = core.skins().listing();
        exchange.getResponseHeaders().set("ETag", listing.etag());
        if (matches(exchange.getRequestHeaders().get("If-None-Match"), listing.etag())) {
            sendEmpty(exchange, 304);
        } else {
            sendJson(exchange, 200, listing.json());
        }
    }

    /** Whether one of the tags of {@code If-None-Match} is this one, weak or not. */
    private static boolean matches(List<String> headers, String etag) {
        if (headers == null) {
            return false;
        }
        for (String header : headers) {
            for (String part : header.split(",")) {
                String tag = part.trim();
                // A proxy that compresses the answer, such as Cloudflare, makes the tag weak.
                if (tag.equals("*") || (tag.startsWith("W/") ? tag.substring(2) : tag).equals(etag)) {
                    return true;
                }
            }
        }
        return false;
    }

    private void deleteDevice(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        deadlines.get().disarm();
        devices.revoke(device.player(), device.id());
        sendEmpty(exchange, 204);
    }

    /** For a phone that paired again and could not revoke its old token at the old address. */
    private void revokeDevice(HttpExchange exchange) throws IOException, Refusal {
        authenticate(exchange);
        String hash = string(body(exchange), "tokenHash");
        if (!TOKEN_HASH.matcher(hash).matches()) {
            throw new Refusal(400, "bad_request");
        }
        deadlines.get().disarm();
        devices.revokeToken(hash);
        sendEmpty(exchange, 204);
    }

    private void push(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        deadlines.get().disarm();
        Optional<PushStore.Settings> settings = core.pusher().store().get(device.id());
        JsonObject response = new JsonObject();
        JsonArray methods = new JsonArray();
        methods.add(PushStore.Settings.BARK);
        response.add("methods", methods);
        JsonArray kinds = new JsonArray();
        PushStore.Settings.KINDS.forEach(kinds::add);
        response.add("kinds", kinds);
        response.addProperty("state",
                settings.map(s -> s.failed() ? "failed" : "on").orElse("off"));
        settings.ifPresent(s -> s.toJson().entrySet()
                .forEach(field -> response.add(field.getKey(), field.getValue())));
        sendJson(exchange, 200, response.toString());
    }

    private void setPush(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        JsonObject body = body(exchange);
        String language = pushLanguage(body);
        boolean msg = flag(body, "msg");
        boolean mention = flag(body, "mention");
        boolean follow = flag(body, "follow");
        boolean death = flag(body, "death");
        boolean advancement = flag(body, "advancement");
        // Apps from before there were quests do not send it.
        boolean quest = body.has("quest") && flag(body, "quest");
        List<PlayerRef> followed = followed(body, device.player());
        PushStore store = core.pusher().store();
        store.update(device.id(), stored -> {
            String url = pushAddress(body, stored);
            // Only a new address, which may be the same one, ends a failure.
            boolean failed =
                    !body.has("url") && stored.map(PushStore.Settings::failed).orElse(false);
            return new PushStore.Settings(device.id(), device.player(), url, language, msg,
                    mention, follow, death, advancement, quest, followed, failed);
        });
        // It may have been revoked while the settings were being saved.
        if (devices.list(device.player()).stream().noneMatch(d -> d.id().equals(device.id()))) {
            store.remove(device.id());
        }
        sendEmpty(exchange, 204);
    }

    private void testPush(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        JsonObject body = body(exchange);
        String language = pushLanguage(body);
        String url = pushAddress(body, core.pusher().store().get(device.id()));
        if (!pushTests.tryAcquire(device.id())) {
            throw new Refusal(429, "rate_limited", pushTests.secondsUntilFree(device.id()));
        }
        Pusher.TestResult result = core.pusher().test(url, language);
        if (result == Pusher.TestResult.BUSY) {
            throw new Refusal(429, "rate_limited");
        }
        // Without the reason, which would tell what answers in the network of the server.
        if (result == Pusher.TestResult.FAILED) {
            throw new Refusal(502, "push_failed");
        }
        sendEmpty(exchange, 204);
    }

    private void deletePush(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        deadlines.get().disarm();
        core.pusher().store().remove(device.id());
        sendEmpty(exchange, 204);
    }

    /** Also checks the method, the only one being Bark. */
    private static String pushLanguage(JsonObject body) throws Refusal {
        String language = string(body, "language");
        if (!string(body, "method").equals(PushStore.Settings.BARK)
                || !LANGUAGES.contains(language)) {
            throw new Refusal(400, "bad_request");
        }
        return language;
    }

    /** The one in the request, or else the stored one. */
    private static String pushAddress(JsonObject body, Optional<PushStore.Settings> stored)
            throws Refusal {
        if (body.has("url")) {
            return BarkClient.address(string(body, "url"))
                    .orElseThrow(() -> new Refusal(400, "bad_url"));
        }
        return stored.map(PushStore.Settings::url)
                .orElseThrow(() -> new Refusal(400, "bad_request"));
    }

    private static boolean flag(JsonObject body, String name) throws Refusal {
        JsonElement value = body.get(name);
        if (value == null || !value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
            throw new Refusal(400, "bad_request");
        }
        return value.getAsBoolean();
    }

    private static List<PlayerRef> followed(JsonObject body, UUID self) throws Refusal {
        JsonElement value = body.get("followed");
        if (value == null || !value.isJsonArray() || value.getAsJsonArray().size() > MAX_FOLLOWED) {
            throw new Refusal(400, "bad_request");
        }
        List<PlayerRef> followed = new ArrayList<>();
        Set<UUID> seen = new HashSet<>();
        for (JsonElement element : value.getAsJsonArray()) {
            if (!element.isJsonObject()) {
                throw new Refusal(400, "bad_request");
            }
            String id = string(element.getAsJsonObject(), "uuid");
            String name = clean(string(element.getAsJsonObject(), "name"));
            UUID uuid;
            try {
                uuid = UUID.fromString(id);
            } catch (IllegalArgumentException e) {
                throw new Refusal(400, "bad_request");
            }
            // fromString also accepts shortened forms.
            if (!uuid.toString().equalsIgnoreCase(id) || uuid.equals(self) || !seen.add(uuid)
                    || name.isBlank() || name.length() > MAX_DEVICE_NAME) {
                throw new Refusal(400, "bad_request");
            }
            followed.add(new PlayerRef(uuid, name));
        }
        return followed;
    }

    /** Hands a request to the threads of the map, which answer and close it. */
    private void onMapThread(HttpExchange exchange, String route, Answer answer)
            throws IOException, Refusal {
        deadlines.get().disarm();
        boolean taken = maps.submit(() -> {
            Deadline deadline = new Deadline();
            deadlines.set(deadline);
            try {
                if (closing) {
                    exchange.close();
                    return;
                }
                deadline.arm(tuning.requestTimeout().multipliedBy(MAP_TIME));
                answer(exchange, new String[] {route}, answer);
            } finally {
                deadline.disarm();
                deadlines.remove();
            }
        });
        if (!taken) {
            // Not part of the protocol: the web page only needs to know that it did not get it.
            exchange.getResponseHeaders().set("Cache-Control", "no-store");
            sendEmpty(exchange, 503);
        }
    }

    private void map(HttpExchange exchange) throws IOException, Refusal {
        authenticate(exchange);
        onMapThread(exchange, "/api/v1/map", () -> {
            String listing = blueMap.listing()
                    .orElseThrow(() -> new Refusal(404, "no_map"));
            sendJson(exchange, 200, listing);
        });
    }

    private void mapSession(HttpExchange exchange) throws IOException, Refusal {
        DeviceStore.Device device = authenticate(exchange);
        deadlines.get().disarm();
        if (!blueMap.isEnabled()) {
            throw new Refusal(404, "no_map");
        }
        JsonObject response = new JsonObject();
        response.addProperty("cookie", mapSessions.create(device));
        response.addProperty("maxAge", MapSessions.AGE.toSeconds());
        sendJson(exchange, 200, response.toString());
    }

    /** Everything is checked here, so that only requests of paired phones reach the map threads. */
    private void mapFile(HttpExchange exchange, String path) throws IOException, Refusal {
        if (!exchange.getRequestMethod().equals("HEAD")) {
            require(exchange, "GET");
        }
        authenticateCookie(exchange);
        String query = exchange.getRequestURI().getRawQuery();
        if (!blueMap.isEnabled() || !MapRelay.isSafe(path, query)) {
            throw new Refusal(404, "not_found");
        }
        // Nothing needs one, and a thread must not wait for one that never comes.
        if (announcesBody(exchange)) {
            throw new Refusal(400, "bad_request");
        }
        onMapThread(exchange, "the map",
                () -> {
                    Duration limit = tuning.requestTimeout();
                    long end = System.nanoTime() + limit.multipliedBy(MAP_TIME).toNanos();
                    maps.relay(exchange, path, query, limit, () -> {
                        // Rearming would clear an interrupt of an alarm that has just fired.
                        long left = end - System.nanoTime();
                        if (left <= 0 || Thread.currentThread().isInterrupted()) {
                            throw new InterruptedIOException("The time for a map file is up");
                        }
                        Duration rest = Duration.ofNanos(left);
                        deadlines.get().arm(rest.compareTo(limit) < 0 ? rest : limit);
                    });
                });
    }

    /** As {@link #authenticate}, and also refuses a device that was revoked since. */
    private void authenticateCookie(HttpExchange exchange) throws Refusal {
        for (String header : exchange.getRequestHeaders().getOrDefault("Cookie", List.of())) {
            for (String cookie : header.split(";")) {
                String[] pair = cookie.trim().split("=", 2);
                if (pair.length != 2 || !pair[0].equals(MAP_COOKIE)) {
                    continue;
                }
                Optional<DeviceStore.Device> device = mapSessions.device(pair[1])
                        .filter(d -> devices.list(d.player()).stream()
                                .anyMatch(other -> other.id().equals(d.id())));
                if (device.isPresent()) {
                    if (!game.isAllowed(device.get().player())) {
                        throw new Refusal(403, "not_allowed");
                    }
                    return;
                }
            }
        }
        throw new Refusal(401, "unauthorized");
    }

    private static String token(HttpExchange exchange) {
        String header = exchange.getRequestHeaders().getFirst("Authorization");
        return header != null && header.regionMatches(true, 0, "Bearer ", 0, 7)
                ? header.substring(7).trim()
                : null;
    }

    private DeviceStore.Device authenticate(HttpExchange exchange) throws Refusal {
        DeviceStore.Device device = devices.authenticate(token(exchange))
                .orElseThrow(() -> new Refusal(401, "unauthorized"));
        if (!game.isAllowed(device.player())) {
            throw new Refusal(403, "not_allowed");
        }
        return device;
    }

    /** The player as they are called now. Empty if the device was revoked a moment ago. */
    private PlayerRef sender(DeviceStore.Device device) throws Refusal {
        if (devices.isOutdated(device.player())) {
            throw new Refusal(400, "bad_request");
        }
        return devices.player(device.player())
                .orElseThrow(() -> new Refusal(401, "unauthorized"));
    }

    /** Counted per device, so only for messages whose content is acceptable. */
    private void countMessage(DeviceStore.Device device) throws Refusal {
        if (!messages.tryAcquire(device.id())) {
            throw new Refusal(429, "rate_limited", messages.secondsUntilFree(device.id()));
        }
    }

    private JsonObject body(HttpExchange exchange) throws IOException, Refusal {
        String declared = exchange.getRequestHeaders().getFirst("Content-Length");
        if (declared != null && Long.parseLong(declared.trim()) > MAX_BODY) {
            throw new Refusal(413, "too_long");
        }
        byte[] bytes = exchange.getRequestBody().readNBytes(MAX_BODY + 1);
        if (bytes.length > MAX_BODY) {
            throw new Refusal(413, "too_long");
        }
        // Saving a device must not be interrupted.
        deadlines.get().disarm();
        deadlines.get().bodyRead = true;
        return object(new String(bytes, StandardCharsets.UTF_8));
    }

    /**
     * Strict, unlike {@code JsonParser}, which takes unquoted names and single quotes. Gson reads
     * nested values by recursion, so the depth is checked before it gets them.
     */
    private static JsonObject object(String json) throws Refusal {
        if (tooDeep(json)) {
            throw new Refusal(400, "bad_request");
        }
        try {
            JsonReader reader = new JsonReader(new StringReader(json));
            reader.setLenient(false);
            JsonElement value = JSON.read(reader);
            if (reader.peek() != JsonToken.END_DOCUMENT) {
                throw new Refusal(400, "bad_request");
            }
            return value.getAsJsonObject();
        } catch (IOException | RuntimeException e) {
            throw new Refusal(400, "bad_request");
        }
    }

    private static boolean tooDeep(String json) {
        int depth = 0;
        boolean quoted = false;
        for (int i = 0; i < json.length(); i++) {
            char c = json.charAt(i);
            if (quoted) {
                if (c == '\\') {
                    i++;
                } else if (c == '"') {
                    quoted = false;
                }
            } else if (c == '"') {
                quoted = true;
            } else if (c == '[' || c == '{') {
                if (++depth > MAX_DEPTH) {
                    return true;
                }
            } else if (c == ']' || c == '}') {
                depth--;
            }
        }
        return false;
    }

    private static String string(JsonObject body, String name) throws Refusal {
        JsonElement value = body.get(name);
        if (value == null || !value.isJsonPrimitive() || !value.getAsJsonPrimitive().isString()) {
            throw new Refusal(400, "bad_request");
        }
        return value.getAsString();
    }

    private static String text(JsonObject body) throws Refusal {
        String text = clean(string(body, "text"));
        if (text.isBlank()) {
            throw new Refusal(400, "bad_request");
        }
        if (text.length() > MAX_TEXT) {
            throw new Refusal(413, "too_long");
        }
        return text;
    }

    /** Without {@code §}, which starts a formatting code, and line breaks and control characters. */
    private static String clean(String input) {
        StringBuilder cleaned = new StringBuilder(input.length());
        input.codePoints()
                .filter(c -> c != '§' && !Character.isISOControl(c)
                        && Character.getType(c) != Character.LINE_SEPARATOR
                        && Character.getType(c) != Character.PARAGRAPH_SEPARATOR)
                .forEach(cleaned::appendCodePoint);
        return cleaned.toString();
    }

    private static long number(HttpExchange exchange, String name, long ifMissing) throws Refusal {
        String query = exchange.getRequestURI().getRawQuery();
        if (query == null) {
            return ifMissing;
        }
        for (String part : query.split("&")) {
            int equals = part.indexOf('=');
            if ((equals < 0 ? part : part.substring(0, equals)).equals(name)) {
                String value = equals < 0 ? "" : part.substring(equals + 1);
                if (value.matches("[0-9]{1,19}")) {
                    try {
                        return Long.parseLong(value);
                    } catch (NumberFormatException e) {
                        // Too large for a long.
                    }
                }
                throw new Refusal(400, "bad_request");
            }
        }
        return ifMissing;
    }

    private static JsonObject player(PlayerRef player) {
        JsonObject json = new JsonObject();
        json.addProperty("uuid", player.uuid().toString());
        json.addProperty("name", player.name());
        return json;
    }

    private JsonObject server() {
        JsonObject json = new JsonObject();
        json.addProperty("id", serverId.toString());
        json.addProperty("name", game.serverName());
        return json;
    }

    private void sendJson(HttpExchange exchange, int status, String json) throws IOException {
        send(exchange, status, "application/json; charset=utf-8", json);
    }

    private void sendEmpty(HttpExchange exchange, int status) throws IOException {
        deadlines.get().arm();
        exchange.sendResponseHeaders(status, -1);
        exchange.close();
    }

    private void send(HttpExchange exchange, int status, String type, String content)
            throws IOException {
        byte[] bytes = content.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().set("Content-Type", type);
        exchange.getResponseHeaders().set("Cache-Control", "no-store");
        // A client that does not read, or a body it never finishes, must not keep the thread.
        deadlines.get().arm();
        // Closing reads the rest of a body that was refused unread. A few threads may wait for it,
        // so that the client surely gets the answer. The others drop the connection instead, or
        // strangers who never send it could take every thread.
        boolean unread = !deadlines.get().bodyRead && announcesBody(exchange);
        boolean wait = unread && lingering.tryAcquire();
        boolean drop = unread && !wait;
        try {
            if (unread) {
                exchange.getResponseHeaders().set("Connection", "close");
            }
            // Not for a chunked body: after a chunk, reading waits for what follows it.
            if (drop && !exchange.getRequestHeaders().containsKey("Transfer-Encoding")) {
                readWhatArrived(exchange.getRequestBody());
            }
            if (exchange.getRequestMethod().equals("HEAD")) {
                // Sending these headers already closes, so there is no answer to give first.
                if (!drop) {
                    exchange.sendResponseHeaders(status, -1);
                }
            } else {
                exchange.sendResponseHeaders(status, bytes.length);
                try (OutputStream out = exchange.getResponseBody()) {
                    out.write(bytes);
                    out.flush();
                    if (drop) {
                        Thread.currentThread().interrupt();
                    }
                }
            }
            exchange.close();
        } finally {
            if (wait) {
                lingering.release();
            }
        }
    }

    private static boolean announcesBody(HttpExchange exchange) {
        String length = exchange.getRequestHeaders().getFirst("Content-Length");
        return exchange.getRequestHeaders().containsKey("Transfer-Encoding")
                || length != null && !length.trim().equals("0");
    }

    /** Closing a connection with unread input resets it, and the answer can be lost with it. */
    private static void readWhatArrived(InputStream body) throws IOException {
        byte[] buffer = new byte[1024];
        for (int left = MAX_BODY; left > 0 && body.available() > 0; ) {
            int read = body.read(buffer);
            if (read < 0) {
                return;
            }
            left -= read;
        }
    }
}
