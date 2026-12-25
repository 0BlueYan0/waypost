package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.PUBLIC_URL;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.zip.GZIPOutputStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.BlueMap;
import waypost.common.http.Support.Fixture;
import waypost.common.http.Support.Response;
import waypost.common.http.Support.TestClock;

/** {@code GET /api/v1/map}. */
class MapTest {
    @TempDir
    Path dir;

    private FakeBlueMap blueMap;

    @BeforeEach
    void startBlueMap() throws IOException {
        blueMap = new FakeBlueMap();
    }

    @AfterEach
    void stopBlueMap() {
        blueMap.close();
    }

    private Fixture fixture() throws IOException {
        return new Fixture(dir, PUBLIC_URL, blueMap.url(), null);
    }

    private static JsonObject map(Fixture f, String token) throws IOException {
        Response response = f.get("/api/v1/map", token);
        assertEquals(200, response.status(), response.body());
        return response.json();
    }

    private static List<String> values(JsonObject response, String list, String name) {
        List<String> values = new ArrayList<>();
        response.getAsJsonArray(list)
                .forEach(e -> values.add(e.getAsJsonObject().get(name).getAsString()));
        return values;
    }

    private static List<String> sorted(JsonArray array) {
        List<String> values = new ArrayList<>();
        array.forEach(e -> values.add(e.toString()));
        values.sort(null);
        return values;
    }

    private static void assertNoMap(Fixture f, String token) throws IOException {
        Response response = f.get("/api/v1/map", token);
        assertEquals(404, response.status(), response.body());
        assertEquals("{\"error\":\"no_map\"}", response.body());
    }

    private void oneMap() {
        blueMap.put("/settings.json", "{\"maps\":[\"world\"]}");
        blueMap.put("/maps/world/settings.json", "{\"name\":\"Home\"}");
        blueMap.put("/maps/world/live/players.json", "{}");
    }

    @ParameterizedTest
    @ValueSource(strings = {"5.3", "5.12"})
    void listsTheMapsAndPlayersOfRealFiles(String version) throws Exception {
        blueMap.serveReal(version);
        try (Fixture f = fixture()) {
            JsonObject response = map(f, f.pair(ALEX));

            assertEquals(FakeBlueMap.mapIds(version), values(response, "maps", "id"));
            assertTrue(values(response, "maps", "name").contains("world (overworld)"));
            assertEquals(List.of("Alex", "Sam"), values(response, "players", "name"));
            assertEquals(List.of("world", "world"), values(response, "players", "map"));
            JsonObject alex = response.getAsJsonArray("players").get(0).getAsJsonObject();
            assertEquals(-0.5, alex.get("x").getAsDouble());
            assertEquals(-60, alex.get("y").getAsDouble());
            assertEquals(-8.5, alex.get("z").getAsDouble());
        }
    }

    @Test
    void answersAsTheSampleShows() throws Exception {
        JsonObject expected = JsonParser.parseString(Files.readString(Path.of(
                System.getProperty("waypost.samples"), "map-response.json"))).getAsJsonObject();
        JsonArray ids = new JsonArray();
        for (var element : expected.getAsJsonArray("maps")) {
            JsonObject map = element.getAsJsonObject();
            String id = map.get("id").getAsString();
            ids.add(id);
            blueMap.put("/maps/" + id + "/settings.json", map.toString());
            JsonArray players = new JsonArray();
            expected.getAsJsonArray("players").forEach(p -> {
                JsonObject from = p.getAsJsonObject();
                JsonObject to = new JsonObject();
                to.add("uuid", from.get("uuid"));
                to.add("name", from.get("name"));
                to.addProperty("foreign", !from.get("map").getAsString().equals(id));
                JsonObject position = new JsonObject();
                for (String axis : List.of("x", "y", "z")) {
                    position.add(axis, from.get(axis));
                }
                to.add("position", position);
                players.add(to);
            });
            blueMap.put("/maps/" + id + "/live/players.json", "{\"players\":" + players + "}");
        }
        blueMap.put("/settings.json", "{\"maps\":" + ids + "}");
        try (Fixture f = fixture()) {
            JsonObject response = map(f, f.pair(ALEX));

            // Which map is read first decides the order of the players.
            assertEquals(expected.get("maps"), response.get("maps"));
            assertEquals(sorted(expected.getAsJsonArray("players")),
                    sorted(response.getAsJsonArray("players")));
        }
    }

    @Test
    void readsCompressedSettingsAndOtherDataFolders() throws Exception {
        blueMap.put("/settings.json",
                "{\"maps\":[\"world\"],\"mapDataRoot\":\"data\",\"liveDataRoot\":\"now\"}");
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (GZIPOutputStream gzip = new GZIPOutputStream(bytes)) {
            gzip.write("{\"name\":\"Home\"}".getBytes(StandardCharsets.UTF_8));
        }
        // Without Content-Encoding: the content alone has to tell.
        blueMap.put("/data/world/settings.json", 200, Map.of(), bytes.toByteArray());
        blueMap.put("/now/world/live/players.json", """
                {"players":[{"uuid":"36532b5e-c442-3dbb-a24c-c7e55d0f979a","name":"Alex",
                "foreign":false,"position":{"x":1,"y":2,"z":3}}]}""");
        try (Fixture f = fixture()) {
            JsonObject response = map(f, f.pair(ALEX));

            assertEquals(List.of("Home"), values(response, "maps", "name"));
            assertEquals(List.of("Alex"), values(response, "players", "name"));
        }
    }

    @Test
    void leavesOutWhatItCannotRead() throws Exception {
        blueMap.put("/settings.json", "{\"maps\":[\"gone\",\"broken\",\"world\","
                + "\"../x\",\"a/b\",\"a?b\",\"a%2e\",\"..\",\".\",7,null]}");
        blueMap.put("/maps/broken/settings.json", "{\"name\":");
        blueMap.put("/maps/world/settings.json", "{}");
        blueMap.put("/maps/world/live/players.json", """
                {"players":[
                {"uuid":"nope","name":"A","foreign":false,"position":{"x":1,"y":2,"z":3}},
                {"uuid":"36532b5e-c442-3dbb-a24c-c7e55d0f979a","foreign":false},
                {"uuid":"36532b5e-c442-3dbb-a24c-c7e55d0f979a","name":"A","foreign":false,
                "position":{"x":1e999,"y":2,"z":3}},
                {"uuid":"36532b5e-c442-3dbb-a24c-c7e55d0f979a","name":"A",
                "position":{"x":1,"y":2,"z":3}},
                5,
                {"uuid":"f532bcd7-7c7f-3a67-b540-4530d9614222","name":"Sam","foreign":false,
                "position":{"x":1,"y":2,"z":3}}]}""");
        try (Fixture f = fixture()) {
            JsonObject response = map(f, f.pair(ALEX));

            // A map without a name of its own is called by its id.
            assertEquals(List.of("world"), values(response, "maps", "name"));
            assertEquals(List.of("Sam"), values(response, "players", "name"));
            assertEquals(List.of("/settings.json", "/maps/gone/settings.json",
                            "/maps/broken/settings.json", "/maps/world/settings.json",
                            "/maps/world/live/players.json"),
                    blueMap.seen.stream().map(FakeBlueMap.Seen::uri).toList());
        }
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "nonsense", "[]", "{}", "{\"maps\":1}", "{\"maps\":[]}", "{\"maps\":[\"world\"]",
        "{\"maps\":[\"missing\"]}",
        "{\"maps\":[\"world\"],\"mapDataRoot\":\"http://other.example\"}",
        "{\"maps\":[\"world\"],\"liveDataRoot\":\"../..\"}",
    })
    void thereIsNoMapWithoutUsableSettings(String settings) throws Exception {
        oneMap();
        blueMap.put("/settings.json", settings);
        try (Fixture f = fixture()) {
            assertNoMap(f, f.pair(ALEX));
        }
    }

    @Test
    void thereIsNoMapWithoutBlueMap() throws Exception {
        String closed;
        try (ServerSocket socket = new ServerSocket(0)) {
            closed = "http://127.0.0.1:" + socket.getLocalPort();
        }
        for (String url : List.of("", closed)) {
            try (Fixture f = new Fixture(dir, PUBLIC_URL, url, null)) {
                assertNoMap(f, f.pair(ALEX));
            }
        }
        // It has not rendered anything yet.
        try (Fixture f = fixture()) {
            assertNoMap(f, f.pair(ALEX));
        }
    }

    @Test
    void anOversizedFileIsNotTaken() throws Exception {
        oneMap();
        blueMap.put("/settings.json",
                "{\"maps\":[\"world\"],\"other\":\"" + "x".repeat(1024 * 1024) + "\"}");
        try (Fixture f = fixture()) {
            assertNoMap(f, f.pair(ALEX));
        }
    }

    @Test
    void asksBlueMapOnlySoOften() throws Exception {
        oneMap();
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            map(f, token);
            map(f, token);
            assertEquals(1, blueMap.requests("/live/players.json"));
            assertEquals(1, blueMap.requests("/maps/world/settings.json"));

            f.clock.advance(Duration.ofSeconds(1));
            map(f, token);
            assertEquals(2, blueMap.requests("/live/players.json"));
            assertEquals(1, blueMap.requests("/maps/world/settings.json"));

            f.clock.advance(Duration.ofSeconds(59));
            map(f, token);
            assertEquals(2, blueMap.requests("/maps/world/settings.json"));
        }
    }

    @Test
    void manyPhonesAtOnceAskBlueMapOnce() throws Exception {
        oneMap();
        ExecutorService phones = Executors.newFixedThreadPool(12);
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            blueMap.hold = new java.util.concurrent.CountDownLatch(1);
            List<Future<Response>> responses = new ArrayList<>();
            for (int i = 0; i < 12; i++) {
                responses.add(phones.submit(() -> f.get("/api/v1/map", token)));
            }
            Support.await(() -> !blueMap.seen.isEmpty());
            Thread.sleep(200);
            blueMap.hold.countDown();
            for (Future<Response> response : responses) {
                assertEquals(200, response.get().status());
            }
            assertEquals(3, blueMap.seen.size());
        } finally {
            phones.shutdownNow();
        }
    }

    @Test
    void aBlueMapThatDoesNotAnswerIsGivenUpOn() throws Exception {
        oneMap();
        blueMap.hold = new java.util.concurrent.CountDownLatch(1);
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            long start = System.nanoTime();
            assertNoMap(f, token);
            assertTrue(System.nanoTime() - start < Duration.ofSeconds(5).toNanos());
        }
    }

    @Test
    void thereIsNoMapOnceBlueMapNoLongerAnswers() throws Exception {
        oneMap();
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            map(f, token);
            // Ends the connection without any answer.
            blueMap.handler = exchange -> exchange.close();
            f.clock.advance(Duration.ofSeconds(1));
            assertNoMap(f, token);

            blueMap.handler = null;
            long asked = blueMap.requests("/settings.json");
            f.clock.advance(Duration.ofSeconds(1));
            map(f, token);
            // The list from before is not trusted any more.
            assertEquals(asked + 2, blueMap.requests("/settings.json"));
        }
    }

    @Test
    void theMapStaysWhileBlueMapStillAnswersSomething() throws Exception {
        oneMap();
        blueMap.put("/settings.json", "{\"maps\":[\"world\",\"other\"]}");
        blueMap.put("/maps/other/settings.json", "{}");
        blueMap.put("/maps/other/live/players.json", "{}");
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            map(f, token);
            blueMap.handler = exchange -> {
                if (exchange.getRequestURI().getPath().contains("/world/")) {
                    exchange.close();
                    return;
                }
                exchange.sendResponseHeaders(404, -1);
                exchange.close();
            };
            f.clock.advance(Duration.ofSeconds(1));
            assertEquals(List.of("world", "other"), values(map(f, token), "maps", "id"));
        }
    }

    @Test
    void headersThatNeverEndAreGivenUpOnInTime() throws Exception {
        try (ServerSocket slow = new ServerSocket(0, 10, InetAddress.getByName("127.0.0.1"))) {
            Thread drip = new Thread(() -> {
                try (Socket socket = slow.accept()) {
                    OutputStream out = socket.getOutputStream();
                    out.write("HTTP/1.1 200 OK\r\nX-Slow: ".getBytes(StandardCharsets.US_ASCII));
                    for (int i = 0; i < 100; i++) {
                        out.write('a');
                        out.flush();
                        Thread.sleep(300);
                    }
                } catch (IOException | InterruptedException e) {
                    // Waypost gave up, or the test is over.
                }
            });
            drip.setDaemon(true);
            drip.start();
            try (Fixture f = new Fixture(
                    dir, PUBLIC_URL, "http://127.0.0.1:" + slow.getLocalPort(), null)) {
                String token = f.pair(ALEX);
                long start = System.nanoTime();
                assertNoMap(f, token);
                long took = Duration.ofNanos(System.nanoTime() - start).toMillis();
                assertTrue(took < 5000, took + " ms");
            } finally {
                drip.interrupt();
            }
        }
    }

    /** The players of a map, with Alex as one of its own or as one who is elsewhere. */
    private void playersOf(String map, boolean alex) {
        blueMap.put("/maps/" + map + "/live/players.json", """
                {"players":[{"uuid":"36532b5e-c442-3dbb-a24c-c7e55d0f979a","name":"Alex",
                "foreign":%s,"position":{"x":1,"y":2,"z":3}}]}""".formatted(!alex));
    }

    /** Maps {@code map0} and so on, with Alex on the last one, which is asked last. */
    private void manyMaps(int count) {
        JsonArray ids = new JsonArray();
        for (int i = 0; i < count; i++) {
            String id = "map" + i;
            ids.add(id);
            blueMap.put("/maps/" + id + "/settings.json", "{}");
            playersOf(id, i == count - 1);
        }
        blueMap.put("/settings.json", "{\"maps\":" + ids + "}");
    }

    /** Maps {@code a} and {@code b}, with Alex on the first one. */
    private void twoMaps() {
        blueMap.put("/settings.json", "{\"maps\":[\"a\",\"b\"]}");
        for (String id : List.of("a", "b")) {
            blueMap.put("/maps/" + id + "/settings.json", "{}");
            playersOf(id, id.equals("a"));
        }
    }

    /** BlueMap as the server uses it, with less time for an answer so that a test is quick. */
    private BlueMap quick(TestClock clock, long budgetMillis) {
        clock.freeze();
        return new BlueMap(blueMap.url(), clock, Duration.ofMillis(budgetMillis));
    }

    private static JsonObject later(BlueMap map, TestClock clock, Duration after) {
        clock.advance(after);
        String listing = map.listing().orElseThrow(() -> new AssertionError("no map"));
        return JsonParser.parseString(listing).getAsJsonObject();
    }

    private static JsonObject later(Fixture f, String token, Duration after) throws IOException {
        f.clock.advance(after);
        return map(f, token);
    }

    @ParameterizedTest
    @CsvSource({"17, 24", "17, 40", "200, 2"})
    void aSlowBlueMapFillsTheMapOverSomeRequests(int count, long delay) throws Exception {
        manyMaps(count);
        blueMap.delayMillis = delay;
        TestClock clock = new TestClock();
        try (BlueMap map = quick(clock, 400)) {
            int listed = 0;
            List<String> players = List.of();
            for (int i = 0; i < 12 && (i < 5 || listed < count || players.isEmpty()); i++) {
                JsonObject response = later(map, clock, Duration.ofMillis(1100));
                int now = response.getAsJsonArray("maps").size();
                assertTrue(now >= listed, listed + " maps became " + now);
                listed = now;
                players = values(response, "players", "map");
            }
            assertEquals(count, listed);
            assertEquals(List.of("map" + (count - 1)), players);
            // Once found, a player stays while the app keeps asking.
            for (int i = 0; i < 3; i++) {
                JsonObject response = later(map, clock, Duration.ofMillis(1100));
                assertEquals(count, response.getAsJsonArray("maps").size());
                assertEquals(players, values(response, "players", "map"));
            }
            // After a pause the names are read once more, and the list does not shrink again.
            JsonObject response = later(map, clock, Duration.ofSeconds(61));
            assertEquals(count, response.getAsJsonArray("maps").size());
            for (int i = 0; i < 5 && values(response, "players", "map").isEmpty(); i++) {
                response = later(map, clock, Duration.ofMillis(1100));
            }
            assertEquals(players, values(response, "players", "map"));
        }
    }

    @ParameterizedTest
    @ValueSource(booleans = {false, true})
    void theMapStaysWhileOnlyThePlayersAreNotAnswered(boolean silent) throws Exception {
        oneMap();
        playersOf("world", true);
        if (silent) {
            blueMap.delays.put("/maps/world/live/players.json", 60_000L);
        } else {
            blueMap.handler = exchange -> {
                if (exchange.getRequestURI().getPath().endsWith("/players.json")) {
                    exchange.close();
                } else {
                    blueMap.reply(exchange);
                }
            };
        }
        TestClock clock = new TestClock();
        try (BlueMap map = quick(clock, 400)) {
            for (int i = 0; i < 6; i++) {
                JsonObject response = later(map, clock, Duration.ofMillis(1100));
                assertEquals(List.of("world"), values(response, "maps", "id"));
                assertEquals(List.of(), values(response, "players", "name"));
            }
            // Now BlueMap is gone altogether.
            blueMap.handler = exchange -> exchange.close();
            clock.advance(Duration.ofMillis(1100));
            assertEquals(Optional.empty(), map.listing());
        }
    }

    @Test
    void aReadCutShortAfterTheListKeepsItsTurnAndPlayers() throws Exception {
        twoMaps();
        TestClock clock = new TestClock();
        try (BlueMap map = quick(clock, 550)) {
            later(map, clock, Duration.ZERO);
            // From now on the three files of the list fit into the time, and one more does not.
            // The two of the players alone do.
            blueMap.delayMillis = 150;
            for (int i = 0; i < 5; i++) {
                assertEquals(List.of("a"), values(
                        later(map, clock, Duration.ofSeconds(10)), "players", "map"));
            }
            // Old enough for the list to be read once more.
            JsonObject response = later(map, clock, Duration.ofSeconds(10));
            assertEquals(2, blueMap.requests("/maps/a/settings.json"));
            assertEquals(List.of("a"), values(response, "players", "map"));

            int before = blueMap.seen.size();
            response = later(map, clock, Duration.ofMillis(1100));
            assertEquals("/maps/a/live/players.json", blueMap.seen.get(before).uri());
            assertEquals(List.of("a"), values(response, "players", "map"));
        }
    }

    @Test
    void aPlayerToldOfByTwoMapsIsOnTheOneAskedLater() throws Exception {
        twoMaps();
        TestClock clock = new TestClock();
        try (BlueMap map = quick(clock, 500)) {
            assertEquals(List.of("a"), values(
                    later(map, clock, Duration.ZERO), "players", "map"));
            // b is cut off, so that it is asked first the next time.
            blueMap.delays.put("/maps/b/live/players.json", 60_000L);
            assertEquals(List.of("a"), values(
                    later(map, clock, Duration.ofMillis(1100)), "players", "map"));
            // Alex has moved to b, and there is no time to ask a once more.
            blueMap.delays.clear();
            blueMap.delays.put("/maps/a/live/players.json", 60_000L);
            playersOf("b", true);
            assertEquals(List.of("b"), values(
                    later(map, clock, Duration.ofMillis(1100)), "players", "map"));
        }
    }

    @Test
    void aSlowBlueMapThatGoesAwayHalfwayIsNoMap() throws Exception {
        manyMaps(17);
        blueMap.delayMillis = 300;
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            assertTrue(map(f, token).getAsJsonArray("maps").size() < 17);
            blueMap.delayMillis = 0;
            blueMap.handler = exchange -> exchange.close();
            f.clock.advance(Duration.ofMillis(1100));
            assertNoMap(f, token);
        }
    }

    @Test
    void aFileThatNeverEndsDoesNotHoldUpTheOthers() throws Exception {
        oneMap();
        blueMap.put("/settings.json", "{\"maps\":[\"stuck\",\"world\"]}");
        var files = blueMap.files;
        blueMap.handler = exchange -> {
            String path = exchange.getRequestURI().getPath();
            if (!path.contains("/stuck/")) {
                byte[] body = files.get(path).body();
                exchange.sendResponseHeaders(200, body.length);
                exchange.getResponseBody().write(body);
                exchange.close();
                return;
            }
            exchange.sendResponseHeaders(200, 0);
            try {
                for (int i = 0; i < 100; i++) {
                    exchange.getResponseBody().write(' ');
                    exchange.getResponseBody().flush();
                    Thread.sleep(300);
                }
            } catch (InterruptedException e) {
                // The test is over.
            }
            exchange.close();
        };
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            // The whole time of this one goes on the file that never ends.
            f.get("/api/v1/map", token);
            JsonObject response = later(f, token, Duration.ofMillis(1100));
            assertEquals(List.of("world"), values(response, "maps", "id"));
        }
    }

    @Test
    void needsATokenAndAllowsOnlyGet() throws Exception {
        oneMap();
        try (Fixture f = fixture()) {
            assertEquals(401, f.get("/api/v1/map", null).status());
            String token = f.pair(ALEX);
            assertEquals(405, f.post("/api/v1/map", token, "{}").status());
            f.game.banned.add(ALEX.uuid());
            assertEquals(403, f.get("/api/v1/map", token).status());
            assertEquals(List.of(), blueMap.seen);
        }
    }
}
