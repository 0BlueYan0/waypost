package waypost.common.http;

import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.BlueMap;

/**
 * Passes the files of BlueMap on to a phone.
 *
 * <p>A web map asks for hundreds of them at once, so this has threads of its own, and everything
 * that waits for BlueMap runs on them. Chat and the other requests are not held up by it.
 */
final class MapRelay {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int THREADS = 16;
    private static final int WAITING = 256;
    private static final int MAX_QUERY = 512;
    private static final Duration CONNECT = Duration.ofSeconds(2);
    private static final String NOT_CACHED = "private, no-cache";
    private static final List<String> SENT = List.of(
            "Accept-Encoding", "If-None-Match", "If-Modified-Since");
    private static final List<String> RETURNED = List.of(
            "Content-Type", "Content-Encoding", "ETag", "Last-Modified");

    private final BlueMap blueMap;
    private final ThreadPoolExecutor threads;

    MapRelay(BlueMap blueMap, ThreadFactory factory) {
        this.blueMap = blueMap;
        this.threads = new ThreadPoolExecutor(THREADS, THREADS, 30, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(WAITING), factory);
        threads.allowCoreThreadTimeOut(true);
    }

    /** False if too many are waiting already. */
    boolean submit(Runnable task) {
        try {
            threads.execute(task);
            return true;
        } catch (RejectedExecutionException e) {
            return false;
        }
    }

    void close() {
        // First, as a thread that waits for BlueMap cannot be interrupted.
        blueMap.close();
        threads.shutdownNow();
        try {
            threads.awaitTermination(1, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    /**
     * Whether {@code path}, what follows {@code /map/}, stays inside BlueMap, however a server on the
     * way decodes it.
     */
    static boolean isSafe(String path, String query) {
        if (query != null && !isSafeQuery(query)) {
            return false;
        }
        StringBuilder decoded = new StringBuilder(path.length());
        for (int i = 0; i < path.length(); i++) {
            char c = path.charAt(i);
            if (c == '%') {
                if (i + 2 >= path.length()) {
                    return false;
                }
                int high = Character.digit(path.charAt(i + 1), 16);
                int low = Character.digit(path.charAt(i + 2), 16);
                char value = (char) (high * 16 + low);
                // An encoded dot or slash is only there to get past a check, and % to encode twice.
                if (high < 0 || low < 0 || value < 0x20 || value == 0x7f
                        || value == '.' || value == '/' || value == '\\' || value == '%') {
                    return false;
                }
                decoded.append(value);
                i += 2;
            } else if (c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9'
                    || "._~-/".indexOf(c) >= 0) {
                decoded.append(c);
            } else {
                return false;
            }
        }
        String plain = decoded.toString();
        return !plain.contains("..") && !plain.contains("//") && !plain.startsWith("/")
                && !isStream(plain);
    }

    /**
     * Whether a web server could take this for {@code live/sse}, which never ends and would hold a
     * thread for as long as the map is open.
     */
    private static boolean isStream(String path) {
        StringBuilder plain = new StringBuilder();
        for (String segment : path.split("/")) {
            if (!segment.isEmpty() && !segment.equals(".")) {
                plain.append('/').append(segment.toLowerCase(Locale.ROOT));
            }
        }
        return plain.toString().endsWith("/live/sse");
    }

    private static boolean isSafeQuery(String query) {
        if (query.length() > MAX_QUERY) {
            return false;
        }
        for (int i = 0; i < query.length(); i++) {
            if (query.charAt(i) <= 0x20 || query.charAt(i) >= 0x7f) {
                return false;
            }
        }
        String lower = query.toLowerCase(Locale.ROOT);
        return !lower.matches(".*%([01][0-9a-f]|7f).*");
    }

    /**
     * Answers a {@code GET} or {@code HEAD} without a body. The exchange is closed afterwards.
     *
     * @param path safe according to {@link #isSafe}
     * @param read     how long BlueMap may be silent
     * @param progress throws once the request has taken too long
     */
    void relay(HttpExchange exchange, String path, String query, Duration read,
            WaypostServer.Progress progress) throws IOException {
        HttpURLConnection from = null;
        boolean complete = false;
        try {
            int status;
            try {
                from = blueMap.open(query == null ? path : path + "?" + query, CONNECT, read);
                from.setRequestMethod(exchange.getRequestMethod());
                for (String name : SENT) {
                    List<String> values = exchange.getRequestHeaders().get(name);
                    if (values != null) {
                        from.setRequestProperty(name, String.join(", ", values));
                    }
                }
                status = from.getResponseCode();
            } catch (IOException | IllegalArgumentException e) {
                LOG.debug("Cannot reach BlueMap: {}", e.toString());
                status = -1;
            }
            // Redirects and errors could say more than a phone should know.
            if (status != 200 && status != 204 && status != 304 && status != 404) {
                headers(exchange, null);
                exchange.sendResponseHeaders(404, -1);
                return;
            }
            headers(exchange, from);
            complete = send(exchange, from, status, progress);
        } finally {
            if (from != null) {
                if (!complete) {
                    from.disconnect();
                }
                blueMap.done(from);
            }
            exchange.close();
        }
    }

    private static boolean send(HttpExchange exchange, HttpURLConnection from, int status,
            WaypostServer.Progress progress) throws IOException {
        long length = from.getContentLengthLong();
        if (exchange.getRequestMethod().equals("HEAD")) {
            if (length >= 0) {
                exchange.getResponseHeaders().set("Content-Length", Long.toString(length));
            }
            exchange.sendResponseHeaders(status, -1);
            return true;
        }
        if (status == 204 || status == 304) {
            exchange.sendResponseHeaders(status, -1);
            return true;
        }
        try (InputStream in = status == 404 ? from.getErrorStream() : from.getInputStream()) {
            if (in == null || length == 0) {
                exchange.sendResponseHeaders(status, -1);
                return true;
            }
            // 0 stands for a length that is not known yet.
            exchange.sendResponseHeaders(status, Math.max(length, 0));
            boolean complete = false;
            try {
                OutputStream out = exchange.getResponseBody();
                byte[] buffer = new byte[16 * 1024];
                long sent = 0;
                for (int count = in.read(buffer); count >= 0; count = in.read(buffer)) {
                    // Writing may only fill a buffer and not notice that the time is up.
                    progress.check();
                    out.write(buffer, 0, count);
                    out.flush();
                    sent += count;
                }
                if (length > 0 && sent < length) {
                    throw new IOException("BlueMap sent less than it announced");
                }
                complete = true;
                return true;
            } finally {
                if (!complete) {
                    // Closing as usual would end a chunked answer as if it were whole. With the
                    // interrupt the connection is dropped instead.
                    Thread.currentThread().interrupt();
                    exchange.close();
                }
            }
        }
    }

    /** Sets what a phone gets of the headers of BlueMap, or of an answer without any. */
    private static void headers(HttpExchange exchange, HttpURLConnection from) {
        Headers headers = exchange.getResponseHeaders();
        List<String> cache = new ArrayList<>();
        if (from != null) {
            for (String name : RETURNED) {
                String value = from.getHeaderField(name);
                if (value != null) {
                    headers.set(name, value);
                }
            }
            for (Map.Entry<String, List<String>> field : from.getHeaderFields().entrySet()) {
                if ("Cache-Control".equalsIgnoreCase(field.getKey())) {
                    for (String value : field.getValue()) {
                        cache.addAll(List.of(value.split(",")));
                    }
                }
            }
        }
        headers.set("Cache-Control", privately(cache));
        headers.set("X-Content-Type-Options", "nosniff");
        headers.set("Referrer-Policy", "no-referrer");
    }

    /** A cache on the way, such as that of Cloudflare, would hand the map to strangers. */
    private static String privately(List<String> directives) {
        StringBuilder kept = new StringBuilder("private");
        for (String directive : directives) {
            String trimmed = directive.trim();
            String lower = trimmed.toLowerCase(Locale.ROOT);
            if (!trimmed.isEmpty() && !lower.equals("public") && !lower.startsWith("private")
                    && !lower.startsWith("s-maxage")) {
                kept.append(", ").append(trimmed);
            }
        }
        return directives.isEmpty() ? NOT_CACHED : kept.toString();
    }
}
