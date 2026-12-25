package waypost.common.http;

import com.google.gson.JsonParser;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import java.io.Closeable;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.stream.Stream;

/** Serves what a test puts into it, the way the web server of BlueMap would. */
final class FakeBlueMap implements Closeable {
    record Seen(String method, String uri, Map<String, List<String>> headers) {}

    record Reply(int status, Map<String, String> headers, byte[] body) {}

    private final HttpServer server;
    private final ExecutorService threads = Executors.newCachedThreadPool();
    final Map<String, Reply> files = new ConcurrentHashMap<>();
    final List<Seen> seen = new CopyOnWriteArrayList<>();
    /** Holds every answer back until it is counted down. */
    volatile CountDownLatch hold = new CountDownLatch(0);
    /** How long every answer takes, unless {@link #delays} has a time for its path. */
    volatile long delayMillis;
    final Map<String, Long> delays = new ConcurrentHashMap<>();
    /** Answers instead of {@link #files} while set. */
    volatile HttpHandler handler;

    FakeBlueMap() throws IOException {
        server = HttpServer.create(
                new InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0);
        server.setExecutor(threads);
        server.createContext("/", this::handle);
        server.start();
    }

    String url() {
        return "http://127.0.0.1:" + server.getAddress().getPort();
    }

    void put(String path, String body) {
        put(path, 200, Map.of("Content-Type", "application/json"),
                body.getBytes(StandardCharsets.UTF_8));
    }

    void put(String path, int status, Map<String, String> headers, byte[] body) {
        files.put(path, new Reply(status, headers, body));
    }

    long requests(String suffix) {
        return seen.stream().filter(s -> s.uri().endsWith(suffix)).count();
    }

    static Path resource(String name) {
        try {
            return Path.of(FakeBlueMap.class.getResource("/bluemap/" + name).toURI());
        } catch (URISyntaxException e) {
            throw new IllegalStateException(e);
        }
    }

    /**
     * The settings files of a real server, with the players of a real server on the map
     * {@code world}. Every map lists them, and only theirs has them as not foreign.
     */
    void serveReal(String version) throws IOException {
        Path root = resource(version);
        put("/settings.json", Files.readString(root.resolve("settings.json")));
        String players = Files.readString(resource("players-5.7.json"));
        try (Stream<Path> maps = Files.list(root.resolve("maps"))) {
            for (Path map : maps.toList()) {
                String id = map.getFileName().toString();
                put("/maps/" + id + "/settings.json",
                        Files.readString(map.resolve("settings.json")));
                put("/maps/" + id + "/live/players.json", id.equals("world")
                        ? players : players.replace("\"foreign\":false", "\"foreign\":true"));
            }
        }
    }

    static List<String> mapIds(String version) throws IOException {
        List<String> ids = new ArrayList<>();
        JsonParser.parseString(Files.readString(resource(version).resolve("settings.json")))
                .getAsJsonObject().getAsJsonArray("maps")
                .forEach(id -> ids.add(id.getAsString()));
        return ids;
    }

    private void handle(HttpExchange exchange) throws IOException {
        seen.add(new Seen(exchange.getRequestMethod(), exchange.getRequestURI().toString(),
                Map.copyOf(exchange.getRequestHeaders())));
        try {
            hold.await();
            Thread.sleep(delays.getOrDefault(exchange.getRequestURI().getPath(), delayMillis));
        } catch (InterruptedException e) {
            exchange.close();
            return;
        }
        if (handler != null) {
            handler.handle(exchange);
            return;
        }
        reply(exchange);
    }

    /** Answers from {@link #files}, also for a {@link #handler} that only changes some. */
    void reply(HttpExchange exchange) throws IOException {
        Reply reply = files.getOrDefault(
                exchange.getRequestURI().getPath(), new Reply(404, Map.of(), new byte[0]));
        reply.headers().forEach(exchange.getResponseHeaders()::set);
        boolean empty = reply.body().length == 0 || exchange.getRequestMethod().equals("HEAD")
                || reply.status() == 204 || reply.status() == 304;
        if (exchange.getRequestMethod().equals("HEAD")) {
            exchange.getResponseHeaders().set("Content-Length", "" + reply.body().length);
        }
        exchange.sendResponseHeaders(reply.status(), empty ? -1 : reply.body().length);
        if (!empty) {
            try (OutputStream out = exchange.getResponseBody()) {
                out.write(reply.body());
            }
        }
        exchange.close();
    }

    @Override
    public void close() {
        hold.countDown();
        server.stop(0);
        threads.shutdownNow();
    }
}
