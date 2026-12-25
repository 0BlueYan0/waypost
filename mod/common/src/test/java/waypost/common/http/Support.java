package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.BooleanSupplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.GameBridge;
import waypost.common.Json;
import waypost.common.PlayerRef;
import waypost.common.WaypostConfig;
import waypost.common.WaypostCore;
import waypost.common.push.BarkClient;

/** A core with a fake game, and a client that speaks HTTP over a plain socket. */
final class Support {
    static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    static final PlayerRef KIM = new PlayerRef(UUID.randomUUID(), "Kim");
    static final String PUBLIC_URL = "https://a.example";
    private static final Pattern CODE = Pattern.compile(">([23456789A-HJKMNP-Z]{8})<");

    private Support() {}

    static final class FakeGame implements GameBridge {
        volatile String serverName = "Example Server";
        final List<PlayerRef> online = new CopyOnWriteArrayList<>();
        final Set<UUID> banned = ConcurrentHashMap.newKeySet();
        final List<String> broadcasts = new CopyOnWriteArrayList<>();
        final List<String> deliveries = new CopyOnWriteArrayList<>();
        /** Thrown by every method while set. */
        volatile Throwable failure;
        /** Runs when a stream checks whether it may send, to hold it at that point. */
        volatile Runnable beforeSend = () -> {};
        /** Runs while a chat message is being handled. */
        volatile Runnable beforeBroadcast = () -> {};

        @Override
        public String serverName() {
            fail();
            return serverName;
        }

        @Override
        public List<PlayerRef> onlinePlayers() {
            fail();
            return List.copyOf(online);
        }

        @Override
        public boolean isAllowed(UUID player) {
            fail();
            if (Thread.currentThread().getName().equals("waypost-stream")) {
                beforeSend.run();
            }
            return !banned.contains(player);
        }

        @Override
        public void broadcastChat(PlayerRef from, String text) {
            fail();
            beforeBroadcast.run();
            broadcasts.add(from.name() + ": " + text);
        }

        @Override
        public void deliverMsg(PlayerRef from, PlayerRef to, String text) {
            fail();
            deliveries.add(from.name() + " -> " + to.name() + ": " + text);
        }

        private void fail() {
            if (failure instanceof Error error) {
                throw error;
            }
            if (failure instanceof RuntimeException exception) {
                throw exception;
            }
        }
    }

    static final class TestClock extends Clock {
        private volatile long offset;
        private volatile long frozenAt;
        /** Slows down requests, so that concurrent ones overlap. */
        volatile long delayInRequests;

        void advance(Duration by) {
            offset += by.toMillis();
        }

        /** Stops time, for tests that expect an exact number of seconds. */
        void freeze() {
            frozenAt = System.currentTimeMillis();
        }

        @Override
        public long millis() {
            if (delayInRequests > 0 && Thread.currentThread().getName().equals("waypost-http")) {
                try {
                    Thread.sleep(delayInRequests);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            return (frozenAt != 0 ? frozenAt : System.currentTimeMillis()) + offset;
        }

        @Override
        public Instant instant() {
            return Instant.ofEpochMilli(millis());
        }

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return this;
        }
    }

    static WaypostConfig config(String publicUrl) {
        return new WaypostConfig(publicUrl, "127.0.0.1", 0, 30, "");
    }

    static WaypostServer.Tuning tuning(Clock clock) {
        return new WaypostServer.Tuning(clock, Duration.ofMillis(100), Duration.ofSeconds(3),
                Duration.ofSeconds(1), Duration.ofDays(1), () -> {}, 1000);
    }

    /** A running core. Closing it closes every stream opened through it. */
    static final class Fixture implements Closeable {
        final Path dir;
        final FakeGame game = new FakeGame();
        final TestClock clock = new TestClock();
        final WaypostCore core;
        final int port;
        private final List<Sse> streams = new ArrayList<>();

        Fixture(Path dir) throws IOException {
            this(dir, PUBLIC_URL, null);
        }

        Fixture(Path dir, String publicUrl, WaypostServer.Tuning tuning) throws IOException {
            this(dir, publicUrl, "", tuning);
        }

        Fixture(Path dir, String publicUrl, String bluemapUrl, WaypostServer.Tuning tuning)
                throws IOException {
            this(dir, publicUrl, bluemapUrl, tuning, new BarkClient());
        }

        /** With notifications going to a fake Bark. */
        Fixture(Path dir, BarkClient bark) throws IOException {
            this(dir, PUBLIC_URL, "", null, bark);
        }

        private Fixture(Path dir, String publicUrl, String bluemapUrl, WaypostServer.Tuning tuning,
                BarkClient bark) throws IOException {
            this.dir = dir;
            core = WaypostCore.start(dir,
                    new WaypostConfig(publicUrl, "127.0.0.1", 0, 30, bluemapUrl), game,
                    tuning != null ? tuning : tuning(clock), bark);
            port = core.port();
        }

        /** Without a body if it is null. */
        Response call(String method, String path, String token, String body)
                throws IOException {
            return Support.request(port, method, path, auth(token),
                    body == null ? null : body.getBytes(StandardCharsets.UTF_8));
        }

        /** The path of a new pairing page for the player. */
        String pairPath(PlayerRef player) {
            String link = core.createPairLink(player);
            return link.substring(link.indexOf("/pair/"));
        }

        String pairCode(PlayerRef player) throws IOException {
            return codeOn(get(pairPath(player), null).body());
        }

        /** Pairs a new phone over HTTP and returns its token. */
        String pair(PlayerRef player) throws IOException {
            Response response = claim(pairCode(player), "Phone");
            assertEquals(200, response.status(), response.body());
            return response.json().get("token").getAsString();
        }

        Response claim(String code, String deviceName) throws IOException {
            JsonObject body = new JsonObject();
            body.addProperty("code", code);
            body.addProperty("deviceName", deviceName);
            return post("/api/v1/pair", null, body.toString());
        }

        /** The players as the game shows them, and then waits until the list has changed. */
        Response see(String token, Map<UUID, String> textures) throws Exception {
            String before = core.skins().listing().etag();
            core.seeSkins(textures);
            await(() -> !core.skins().listing().etag().equals(before));
            return get("/api/v1/skins", token);
        }

        Response skins(String token, String ifNoneMatch) throws IOException {
            Map<String, String> headers = new LinkedHashMap<>(auth(token));
            headers.put("If-None-Match", ifNoneMatch);
            return request(port, "GET", "/api/v1/skins", headers, null);
        }

        Response get(String path, String token) throws IOException {
            return request(port, "GET", path, auth(token), null);
        }

        Response post(String path, String token, String body) throws IOException {
            return request(port, "POST", path, auth(token), body.getBytes(StandardCharsets.UTF_8));
        }

        Response chat(String token, String text) throws IOException {
            JsonObject body = new JsonObject();
            body.addProperty("text", text);
            return post("/api/v1/chat", token, body.toString());
        }

        Response msg(String token, String to, String text) throws IOException {
            JsonObject body = new JsonObject();
            body.addProperty("to", to);
            body.addProperty("text", text);
            return post("/api/v1/msg", token, body.toString());
        }

        List<Event> events(String token, String query) throws IOException {
            Response response = get("/api/v1/events" + query, token);
            assertEquals(200, response.status(), response.body());
            List<Event> events = new ArrayList<>();
            response.json().getAsJsonArray("events")
                    .forEach(e -> events.add(Json.readEvent(e.toString())));
            return events;
        }

        /** Storing happens on another thread, so tests wait for it. */
        List<Event> awaitEvents(String token, int count) throws Exception {
            await(() -> {
                try {
                    return events(token, "?limit=200").size() >= count;
                } catch (IOException e) {
                    return false;
                }
            });
            return events(token, "?limit=200");
        }

        void record(String text) {
            core.record(new Event(0, System.currentTimeMillis(), EventType.CHAT, ALEX, null, text,
                    null, null, "game"));
        }

        Sse stream(String token, String query) throws IOException {
            Sse stream = new Sse(port, "/api/v1/stream" + query, token);
            streams.add(stream);
            return stream;
        }

        @Override
        public void close() throws IOException {
            core.close();
            for (Sse stream : streams) {
                stream.close();
            }
        }
    }

    /** A {@code textures} value as Mojang's session server sends it for a public account. */
    static String textures(int number) throws IOException {
        try (InputStream in = Support.class.getResourceAsStream("/textures-" + number + ".txt")) {
            return new String(in.readAllBytes(), StandardCharsets.US_ASCII).trim();
        }
    }

    static String codeOn(String page) {
        Matcher code = CODE.matcher(page);
        assertTrue(code.find(), page);
        return code.group(1);
    }

    static Map<String, String> auth(String token) {
        return token == null ? Map.of() : Map.of("Authorization", "Bearer " + token);
    }

    static void await(BooleanSupplier condition) throws InterruptedException {
        long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
        while (!condition.getAsBoolean()) {
            assertTrue(System.nanoTime() < end, "timed out");
            Thread.sleep(20);
        }
    }

    record Response(int status, Map<String, String> headers, String body) {
        JsonObject json() {
            return JsonParser.parseString(body).getAsJsonObject();
        }
    }

    static Socket connect(int port) throws IOException {
        Socket socket = new Socket();
        socket.setSoTimeout(15_000);
        socket.connect(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 5_000);
        return socket;
    }

    static void send(Socket socket, String head, byte[] body) throws IOException {
        OutputStream out = socket.getOutputStream();
        out.write(head.getBytes(StandardCharsets.ISO_8859_1));
        if (body != null) {
            out.write(body);
        }
        out.flush();
    }

    static Response request(int port, String method, String path, Map<String, String> headers,
            byte[] body) throws IOException {
        StringBuilder head = new StringBuilder(method + " " + path + " HTTP/1.1\r\n"
                + "Host: localhost\r\nConnection: close\r\n");
        headers.forEach((name, value) -> head.append(name + ": " + value + "\r\n"));
        if (body != null) {
            head.append("Content-Length: " + body.length + "\r\n");
        }
        try (Socket socket = connect(port)) {
            send(socket, head.append("\r\n").toString(), body);
            return read(socket.getInputStream(), method.equals("HEAD"));
        }
    }

    static Response read(InputStream in, boolean headOnly) throws IOException {
        String status = line(in);
        if (status == null) {
            throw new IOException("closed without a response");
        }
        Map<String, String> headers = headers(in);
        byte[] body;
        if (headOnly) {
            body = new byte[0];
        } else if (headers.containsKey("content-length")) {
            body = in.readNBytes(Integer.parseInt(headers.get("content-length")));
        } else if ("chunked".equals(headers.get("transfer-encoding"))) {
            body = new Chunked(in).readAllBytes();
        } else {
            body = new byte[0];
        }
        return new Response(Integer.parseInt(status.split(" ")[1]), headers,
                new String(body, StandardCharsets.UTF_8));
    }

    private static Map<String, String> headers(InputStream in) throws IOException {
        Map<String, String> headers = new LinkedHashMap<>();
        for (String line = line(in); line != null && !line.isEmpty(); line = line(in)) {
            int colon = line.indexOf(':');
            headers.put(line.substring(0, colon).toLowerCase(Locale.ROOT),
                    line.substring(colon + 1).trim());
        }
        return headers;
    }

    /** Null at the end of the input. */
    static String line(InputStream in) throws IOException {
        ByteArrayOutputStream line = new ByteArrayOutputStream();
        for (int b = in.read(); b != '\n'; b = in.read()) {
            if (b < 0) {
                return line.size() == 0 ? null : line.toString(StandardCharsets.UTF_8);
            }
            if (b != '\r') {
                line.write(b);
            }
        }
        return line.toString(StandardCharsets.UTF_8);
    }

    private static final class Chunked extends InputStream {
        private final InputStream in;
        private int left;
        private boolean end;

        Chunked(InputStream in) {
            this.in = in;
        }

        @Override
        public int read() throws IOException {
            if (end) {
                return -1;
            }
            if (left == 0) {
                String size = line(in);
                if (size != null && size.isEmpty()) {
                    size = line(in);
                }
                left = size == null ? 0 : Integer.parseInt(size.trim(), 16);
                if (left == 0) {
                    end = true;
                    return -1;
                }
            }
            left--;
            return in.read();
        }
    }

    /** One open event stream. */
    static final class Sse implements Closeable {
        final Socket socket;
        final int status;
        final Map<String, String> headers;
        private final InputStream body;

        Sse(int port, String path, String token) throws IOException {
            socket = connect(port);
            send(socket, "GET " + path + " HTTP/1.1\r\nHost: localhost\r\n"
                    + "Authorization: Bearer " + token + "\r\n\r\n", null);
            InputStream in = new java.io.BufferedInputStream(socket.getInputStream());
            status = Integer.parseInt(line(in).split(" ")[1]);
            headers = headers(in);
            body = new Chunked(in);
        }

        /** Null when the server has ended the stream. */
        String nextLine() throws IOException {
            try {
                return line(body);
            } catch (java.net.SocketException e) {
                return null;
            }
        }

        /** The next event, skipping pings. Null when the server has ended the stream. */
        Event next() throws IOException {
            for (String line = nextLine(); line != null; line = nextLine()) {
                if (line.startsWith("data: ")) {
                    return Json.readEvent(line.substring(6));
                }
            }
            return null;
        }

        void awaitEnd() throws IOException {
            long end = System.nanoTime() + Duration.ofSeconds(10).toNanos();
            while (nextLine() != null) {
                assertTrue(System.nanoTime() < end, "the stream stays open");
            }
        }

        @Override
        public void close() throws IOException {
            socket.close();
        }
    }
}
