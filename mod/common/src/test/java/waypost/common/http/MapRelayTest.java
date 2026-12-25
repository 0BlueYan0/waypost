package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.PUBLIC_URL;
import static waypost.common.http.Support.SAM;
import static waypost.common.http.Support.await;
import static waypost.common.http.Support.connect;
import static waypost.common.http.Support.request;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.http.Support.Fixture;
import waypost.common.http.Support.Response;

/** {@code /map/} and {@code POST /api/v1/map/session}. */
class MapRelayTest {
    @TempDir
    Path dir;

    private FakeBlueMap blueMap;

    @BeforeEach
    void startBlueMap() throws IOException {
        blueMap = new FakeBlueMap();
        blueMap.put("/", "home");
        blueMap.put("/a.png", "picture");
    }

    @AfterEach
    void stopBlueMap() {
        blueMap.close();
    }

    private Fixture fixture() throws IOException {
        return new Fixture(dir, PUBLIC_URL, blueMap.url(), null);
    }

    private static String session(Fixture f, String token) throws IOException {
        Response response = f.post("/api/v1/map/session", token, "");
        assertEquals(200, response.status(), response.body());
        return response.json().get("cookie").getAsString();
    }

    private static Response get(Fixture f, String cookie, String path) throws IOException {
        return request(f.port, "GET", path, cookie(cookie), null);
    }

    private static Map<String, String> cookie(String cookie) {
        return Map.of("Cookie", "waypost_map=" + cookie);
    }

    @Test
    void givesOutACookie() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            Response response = f.post("/api/v1/map/session", token, "");

            assertTrue(response.json().get("cookie").getAsString().matches("[A-Za-z0-9_-]{43}"));
            assertEquals(3600, response.json().get("maxAge").getAsInt());
            assertEquals(2, response.json().size());
            assertFalse(response.headers().containsKey("set-cookie"));
            assertEquals("no-store", response.headers().get("cache-control"));
            assertEquals(401, f.post("/api/v1/map/session", null, "").status());
            assertEquals(405, f.get("/api/v1/map/session", token).status());
        }
        try (Fixture f = new Fixture(dir, PUBLIC_URL, "", null)) {
            Response response = f.post("/api/v1/map/session", f.pair(SAM), "");
            assertEquals(404, response.status());
            assertEquals("{\"error\":\"no_map\"}", response.body());
        }
    }

    @Test
    void passesTheFilesOfBlueMapOn() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String cookie = session(f, token);

            assertEquals("home", get(f, cookie, "/map/").body());
            assertEquals("picture", get(f, cookie, "/map/a.png?v=1&w=%20x").body());
            assertEquals("/a.png?v=1&w=%20x", blueMap.seen.get(1).uri());
            Response head = request(f.port, "HEAD", "/map/a.png", cookie(cookie), null);
            assertEquals(200, head.status());
            assertEquals("7", head.headers().get("content-length"));
            assertEquals("HEAD", blueMap.seen.get(2).method());
            assertEquals(405, f.post("/map/a.png", token, "{}").status());
            assertEquals(405, request(f.port, "DELETE", "/map/a.png", cookie(cookie), null).status());
            assertEquals(3, blueMap.seen.size());
        }
    }

    @Test
    void sendsBlueMapOnlyTheHeadersItNeeds() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String cookie = session(f, token);
            request(f.port, "GET", "/map/a.png", Map.of(
                    "Cookie", "other=1; waypost_map=" + cookie,
                    "Authorization", "Bearer " + token,
                    "Accept-Encoding", "gzip",
                    "If-None-Match", "\"tag\"",
                    "If-Modified-Since", "Thu, 01 Jan 2026 00:00:00 GMT",
                    "Range", "bytes=0-1",
                    "X-Forwarded-For", "192.0.2.1"), null);

            Map<String, List<String>> sent = blueMap.seen.get(0).headers();
            assertEquals(List.of("gzip"), sent.get("Accept-encoding"));
            assertEquals(List.of("\"tag\""), sent.get("If-none-match"));
            assertEquals(List.of("Thu, 01 Jan 2026 00:00:00 GMT"), sent.get("If-modified-since"));
            for (String name : List.of("Cookie", "Authorization", "Range", "X-forwarded-for")) {
                assertFalse(sent.containsKey(name), name);
            }
            assertFalse(sent.toString().contains(token) || sent.toString().contains(cookie));
        }
    }

    @Test
    void refusesWithoutAValidCookieBeforeAskingBlueMap() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String cookie = session(f, token);
            assertEquals(401, f.get("/map/a.png", null).status());
            assertEquals(401, f.get("/map/a.png", token).status());
            assertEquals(401, get(f, "wrong", "/map/a.png").status());
            assertEquals(401, get(f, token, "/map/a.png").status());

            f.game.banned.add(ALEX.uuid());
            assertEquals(403, get(f, cookie, "/map/a.png").status());
            f.game.banned.clear();
            f.clock.advance(Duration.ofSeconds(3600));
            assertEquals(401, get(f, cookie, "/map/a.png").status());

            String fresh = session(f, token);
            assertEquals(204, request(
                    f.port, "DELETE", "/api/v1/device", Support.auth(token), null).status());
            assertEquals(401, get(f, fresh, "/map/a.png").status());
            assertEquals(List.of(), blueMap.seen);
        }
    }

    @Test
    void theCookieOpensNothingButTheMap() throws Exception {
        try (Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            assertEquals(401, get(f, cookie, "/api/v1/status").status());
            assertEquals(401, f.get("/api/v1/status", cookie).status());
            assertEquals(401, get(f, cookie, "/api/v1/map").status());
        }
    }

    @Test
    void aDeviceHasAtMostFourCookies() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String other = session(f, f.pair(SAM));
            List<String> cookies = new ArrayList<>();
            for (int i = 0; i < 5; i++) {
                cookies.add(session(f, token));
            }
            assertEquals(401, get(f, cookies.get(0), "/map/a.png").status());
            for (String cookie : cookies.subList(1, 5)) {
                assertEquals(200, get(f, cookie, "/map/a.png").status());
            }
            assertEquals(200, get(f, other, "/map/a.png").status());
            // A browser may send an old cookie of the same name first.
            assertEquals(200, request(f.port, "GET", "/map/a.png", Map.of("Cookie",
                    "waypost_map=" + cookies.get(0) + "; waypost_map=" + cookies.get(4)), null)
                    .status());
        }
    }

    @Test
    void nothingLeadsOutOfTheMap() throws Exception {
        try (Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            for (String path : List.of("/map/..", "/map/../a.png", "/map/a/../../a.png",
                    "/map/a/..", "/map/a..b", "/map/%2e%2e/a.png", "/map/%2E%2E/a.png",
                    "/map/.%2e/a.png", "/map/a%2eb", "/map/a%2f..", "/map/a%2F", "/map/a%5cb",
                    "/map/a%5C..", "/map//a.png", "/map/a//b", "/map/%252e%252e/a.png",
                    "/map/%252f", "/map/a%00", "/map/a%0d%0a", "/map/a%25", "/map/a:b",
                    "/map/a@b", "/map/live/sse", "/map/maps/world/live/sse",
                    "/map/maps/world/live/%73se", "/map/live/sse/", "/map/maps/world/live/sse/",
                    "/map/maps/world/live/./sse", "/map/./live/./sse/.", "/map/live/SSE",
                    "/map/maps/world/Live/Sse/", "/map/a.png?" + "q".repeat(513),
                    "/map/a.png?x=%0a", "/map/a.png?x=%00", "/map", "/mapx/a.png")) {
                assertEquals(404, get(f, cookie, path).status(), path);
            }
            // Java refuses these before Waypost sees them.
            for (String path : List.of("/map/a\\..\\b", "/map/%zz")) {
                assertEquals(400, get(f, cookie, path).status(), path);
            }
            assertEquals(List.of(), blueMap.seen);
            assertEquals(200, get(f, cookie, "/map/a.png?" + "q".repeat(512)).status());
        }
    }

    @Test
    void doesNotFollowRedirectsOrPassErrorsOn() throws Exception {
        try (FakeBlueMap other = new FakeBlueMap(); Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            for (int status : List.of(301, 302, 307, 206, 201, 400, 401, 403, 418, 500, 503)) {
                blueMap.put("/x", status,
                        Map.of("Location", other.url() + "/a.png", "WWW-Authenticate", "Basic"),
                        "secret".getBytes(StandardCharsets.UTF_8));
                Response response = get(f, cookie, "/map/x");
                assertEquals(404, response.status(), "" + status);
                assertEquals("", response.body());
                assertFalse(response.headers().containsKey("location"));
                assertEquals("private, no-cache", response.headers().get("cache-control"));
            }
            assertEquals(List.of(), other.seen);
            for (int status : List.of(204, 304, 404)) {
                blueMap.put("/x", status, Map.of(), new byte[0]);
                assertEquals(status, get(f, cookie, "/map/x").status());
            }
        }
    }

    @Test
    void keepsWhatIsNeededAndNothingSharedCachesMayKeep() throws Exception {
        byte[] compressed = {0x1f, (byte) 0x8b, 8, 0, 0, 0, 0, 0, 0, (byte) 0xff, 3, 0};
        blueMap.put("/a.gz", 200, Map.of(
                "Content-Type", "application/json", "Content-Encoding", "gzip",
                "Cache-Control", "public, max-age=86400, s-maxage=60", "ETag", "\"tag\"",
                "Last-Modified", "Thu, 01 Jan 2026 00:00:00 GMT", "Set-Cookie", "a=1",
                "Access-Control-Allow-Origin", "*"), compressed);
        blueMap.put("/b", 200, Map.of("Cache-Control", "max-age=60"), new byte[] {1});
        try (Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket socket = connect(f.port)) {
                Support.send(socket, "GET /map/a.gz HTTP/1.1\r\nHost: localhost\r\nCookie: "
                        + "waypost_map=" + cookie + "\r\nConnection: close\r\n\r\n", null);
                byte[] all = socket.getInputStream().readAllBytes();
                assertArrayEquals(compressed,
                        Arrays.copyOfRange(all, all.length - compressed.length, all.length));
            }
            Response response = get(f, cookie, "/map/a.gz");
            assertEquals("application/json", response.headers().get("content-type"));
            assertEquals("gzip", response.headers().get("content-encoding"));
            assertEquals("" + compressed.length, response.headers().get("content-length"));
            assertEquals("\"tag\"", response.headers().get("etag"));
            assertEquals("Thu, 01 Jan 2026 00:00:00 GMT", response.headers().get("last-modified"));
            assertEquals("private, max-age=86400", response.headers().get("cache-control"));
            assertEquals("nosniff", response.headers().get("x-content-type-options"));
            assertEquals("no-referrer", response.headers().get("referrer-policy"));
            assertFalse(response.headers().containsKey("set-cookie"));
            assertFalse(response.headers().containsKey("access-control-allow-origin"));
            assertEquals("private, max-age=60",
                    get(f, cookie, "/map/b").headers().get("cache-control"));
            assertEquals("private, no-cache",
                    get(f, cookie, "/map/a.png").headers().get("cache-control"));
        }
    }

    @Test
    void worksBehindAPathWhetherTheProxyRemovesItOrNot() throws Exception {
        for (String path : List.of("/x", "/map")) {
            try (Fixture f = new Fixture(dir, PUBLIC_URL + path, blueMap.url(), null)) {
                Response response = f.post(path + "/api/v1/map/session", f.pair(ALEX), "");
                String cookie = response.json().get("cookie").getAsString();
                assertEquals("picture", get(f, cookie, path + "/map/a.png").body());
                assertEquals("picture", get(f, cookie, "/map/a.png").body());
                assertEquals(404, get(f, cookie, "/map").status());
            }
        }
    }

    @Test
    void slowMapRequestsDoNotHoldUpTheChat() throws Exception {
        List<Socket> phones = new ArrayList<>();
        try (Fixture f = hurried(60_000)) {
            String token = f.pair(ALEX);
            String cookie = session(f, token);
            blueMap.hold = new CountDownLatch(1);
            for (int i = 0; i < 40; i++) {
                phones.add(ask(f, cookie, "/map/a.png"));
            }
            await(() -> blueMap.seen.size() >= 16);
            long start = System.nanoTime();
            assertEquals(202, f.chat(token, "hi").status());
            assertTrue(System.nanoTime() - start < Duration.ofSeconds(1).toNanos());
            // Its own threads, no more of them than planned.
            assertEquals(16, blueMap.seen.size());
            blueMap.hold.countDown();
            for (Socket phone : phones) {
                assertEquals(200, Support.read(phone.getInputStream(), false).status());
            }
        } finally {
            for (Socket phone : phones) {
                phone.close();
            }
        }
    }

    private static Socket ask(Fixture f, String cookie, String path) throws IOException {
        Socket socket = connect(f.port);
        Support.send(socket, "GET " + path + " HTTP/1.1\r\nHost: localhost\r\nCookie: waypost_map="
                + cookie + "\r\nConnection: close\r\n\r\n", null);
        return socket;
    }

    @Test
    void turnsPhonesAwayWhenTooManyWait() throws Exception {
        List<Socket> phones = new ArrayList<>();
        try (Fixture f = hurried(60_000)) {
            String cookie = session(f, f.pair(ALEX));
            blueMap.hold = new CountDownLatch(1);
            for (int i = 0; i < 16 + 256; i++) {
                phones.add(ask(f, cookie, "/map/a.png"));
                // The threads that take requests have a queue of their own, which is shorter.
                if (i % 16 == 15) {
                    Thread.sleep(50);
                }
            }
            await(() -> blueMap.seen.size() == 16);
            Thread.sleep(500);
            try (Socket one = ask(f, cookie, "/map/a.png")) {
                Response full = Support.read(one.getInputStream(), false);
                assertEquals(503, full.status());
                assertEquals("no-store", full.headers().get("cache-control"));
            }
        } finally {
            for (Socket phone : phones) {
                phone.close();
            }
        }
    }

    /** Sends without end and says when nobody takes it any more. */
    private AtomicBoolean endless(boolean chunked) {
        AtomicBoolean dropped = new AtomicBoolean();
        blueMap.handler = exchange -> {
            exchange.sendResponseHeaders(200, chunked ? 0 : Long.MAX_VALUE);
            byte[] block = new byte[64 * 1024];
            try (OutputStream out = exchange.getResponseBody()) {
                for (int i = 0; i < 100_000; i++) {
                    out.write(block);
                    out.flush();
                    Thread.sleep(2);
                }
            } catch (IOException e) {
                dropped.set(true);
            } catch (InterruptedException e) {
                // The test is over.
            } finally {
                exchange.close();
            }
        };
        return dropped;
    }

    @Test
    void lettingGoOfAPhoneLetsGoOfBlueMap() throws Exception {
        AtomicBoolean dropped = endless(true);
        try (Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket phone = ask(f, cookie, "/map/big")) {
                assertTrue(phone.getInputStream().readNBytes(100_000).length > 0);
            }
            await(dropped::get);
        }
    }

    @Test
    void aPhoneThatDoesNotReadIsDropped() throws Exception {
        AtomicBoolean dropped = endless(false);
        WaypostServer.Tuning tuning = new WaypostServer.Tuning(java.time.Clock.systemUTC(),
                Duration.ofMillis(100), Duration.ofMillis(300), Duration.ofSeconds(1),
                Duration.ofDays(1), () -> {}, 1000);
        try (Fixture f = new Fixture(dir, PUBLIC_URL, blueMap.url(), tuning)) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket phone = ask(f, cookie, "/map/big")) {
                await(dropped::get);
            }
        }
    }

    private Fixture hurried(int millis) throws IOException {
        return new Fixture(dir, PUBLIC_URL, blueMap.url(), new WaypostServer.Tuning(
                java.time.Clock.systemUTC(), Duration.ofMillis(100), Duration.ofMillis(millis),
                Duration.ofSeconds(1), Duration.ofDays(1), () -> {}, 1000));
    }

    @Test
    void aLargeFileGetsAsLongAsItKeepsMoving() throws Exception {
        blueMap.handler = exchange -> {
            exchange.sendResponseHeaders(200, 30 * 1000);
            try (OutputStream out = exchange.getResponseBody()) {
                for (int i = 0; i < 30; i++) {
                    out.write(new byte[1000]);
                    out.flush();
                    Thread.sleep(100);
                }
            } catch (InterruptedException e) {
                // The test is over.
            }
        };
        // 3 seconds in all, far longer than any single pause.
        try (Fixture f = hurried(400)) {
            String cookie = session(f, f.pair(ALEX));
            assertEquals(30 * 1000, get(f, cookie, "/map/big").body().length());
        }
    }

    @Test
    void noFileTakesForever() throws Exception {
        AtomicBoolean dropped = endless(true);
        try (Fixture f = hurried(100)) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket phone = ask(f, cookie, "/map/big")) {
                // Reads all the time, so only the limit on the whole request can end this.
                assertTrue(phone.getInputStream().transferTo(OutputStream.nullOutputStream()) > 0);
            }
            await(dropped::get);
        }
    }

    @Test
    void aFileThatBreaksOffDoesNotArriveAsAWholeOne() throws Exception {
        blueMap.handler = exchange -> {
            // Chunked, and then the connection ends without the last chunk.
            exchange.sendResponseHeaders(200, 0);
            exchange.getResponseBody().write(new byte[100_000]);
            exchange.getResponseBody().flush();
            throw new IOException("break off");
        };
        try (Fixture f = fixture()) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket phone = ask(f, cookie, "/map/big")) {
                byte[] all;
                try {
                    all = phone.getInputStream().readAllBytes();
                } catch (java.net.SocketException e) {
                    return;
                }
                assertFalse(new String(all, StandardCharsets.ISO_8859_1).endsWith("\r\n0\r\n\r\n"));
            }
        }
    }

    @Test
    void closingStopsTheMapThreadsAtOnce() throws Exception {
        List<Socket> phones = new ArrayList<>();
        try (Fixture f = hurried(60_000)) {
            String cookie = session(f, f.pair(ALEX));
            blueMap.hold = new CountDownLatch(1);
            for (int i = 0; i < 20; i++) {
                phones.add(ask(f, cookie, "/map/a.png"));
            }
            await(() -> blueMap.seen.size() == 16);
            assertTrue(mapThreads() > 0);
            long start = System.nanoTime();
            f.core.close();
            await(() -> mapThreads() == 0);
            assertTrue(System.nanoTime() - start < Duration.ofSeconds(5).toNanos());
        } finally {
            for (Socket phone : phones) {
                phone.close();
            }
        }
    }

    /** Closing is called on the game thread, which must not wait for BlueMap. */
    @ParameterizedTest
    @ValueSource(booleans = {false, true})
    void closingDoesNotWaitForAFileThatStandsStill(boolean chunked) throws Exception {
        CountDownLatch over = new CountDownLatch(1);
        blueMap.handler = exchange -> {
            exchange.sendResponseHeaders(200, chunked ? 0 : 100_000);
            exchange.getResponseBody().write(new byte[1000]);
            exchange.getResponseBody().flush();
            try {
                over.await();
            } catch (InterruptedException e) {
                // The test is over.
            }
            exchange.close();
        };
        // The time of the mod, which is also how long BlueMap may stay silent.
        try (Fixture f = hurried(10_000)) {
            String cookie = session(f, f.pair(ALEX));
            try (Socket phone = ask(f, cookie, "/map/big")) {
                assertEquals(1000, phone.getInputStream().readNBytes(1000).length);
                // Longer than it takes to go back to reading from BlueMap.
                Thread.sleep(300);
                long start = System.nanoTime();
                f.core.close();
                long took = Duration.ofNanos(System.nanoTime() - start).toMillis();
                // One second for the map threads, and nothing on top of it for BlueMap.
                assertTrue(took < 1800, took + " ms");
                await(() -> mapThreads() == 0);
            }
        } finally {
            over.countDown();
        }
    }

    private static long mapThreads() {
        return Thread.getAllStackTraces().keySet().stream()
                .filter(t -> t.isAlive() && t.getName().equals("waypost-map"))
                .count();
    }

    @Test
    void theCookieIsNotLogged() throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        PrintStream original = System.err;
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        String cookie;
        try (Fixture f = fixture()) {
            cookie = session(f, f.pair(ALEX));
            f.game.failure = new IllegalStateException(cookie);
            assertEquals(500, get(f, cookie, "/map/a.png").status());
        } finally {
            System.setErr(original);
        }
        String log = bytes.toString(StandardCharsets.UTF_8);
        assertTrue(log.contains("IllegalStateException"), log);
        assertFalse(log.contains(cookie), log);
    }
}
