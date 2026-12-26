package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.KIM;
import static waypost.common.http.Support.SAM;
import static waypost.common.http.Support.auth;
import static waypost.common.http.Support.await;
import static waypost.common.http.Support.config;
import static waypost.common.http.Support.connect;
import static waypost.common.http.Support.request;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Duration;
import java.time.LocalDate;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;
import waypost.common.WaypostConfig;
import waypost.common.WaypostCore;
import waypost.common.http.Support.Fixture;
import waypost.common.http.Support.Response;
import waypost.common.http.Support.Sse;

class WaypostServerTest {
    @TempDir
    Path dir;

    private Fixture fixture() throws IOException {
        return new Fixture(dir);
    }

    private static JsonElement sample(String name) throws IOException {
        return JsonParser.parseString(
                Files.readString(Path.of(System.getProperty("waypost.samples"), name)));
    }

    /** The same fields with the same kinds of values, at every depth. */
    private static void assertSameShape(JsonElement expected, JsonElement actual) {
        if (expected.isJsonObject()) {
            JsonObject want = expected.getAsJsonObject();
            JsonObject got = actual.getAsJsonObject();
            assertEquals(new TreeSet<>(want.keySet()), new TreeSet<>(got.keySet()));
            want.keySet().forEach(key -> assertSameShape(want.get(key), got.get(key)));
        } else if (expected.isJsonArray()) {
            assertFalse(actual.getAsJsonArray().isEmpty());
            assertSameShape(expected.getAsJsonArray().get(0), actual.getAsJsonArray().get(0));
        } else {
            assertEquals(expected.getAsJsonPrimitive().isNumber(),
                    actual.getAsJsonPrimitive().isNumber(), actual.toString());
        }
    }

    private static void assertError(int status, String code, Response response) {
        assertEquals(status, response.status(), response.body());
        assertEquals("{\"error\":\"" + code + "\"}", response.body());
    }

    private static String retryAfter(Response response) {
        return response.headers().get("retry-after");
    }

    @Test
    void responsesLookLikeTheSamples() throws Exception {
        try (Fixture f = fixture()) {
            f.game.online.add(ALEX);
            Response paired = f.claim(f.pairCode(ALEX), "iPhone");
            assertEquals(200, paired.status());
            assertSameShape(sample("pair-response.json"), paired.json());
            String token = paired.json().get("token").getAsString();

            Response status = f.get("/api/v1/status", token);
            assertEquals(200, status.status());
            assertEquals("application/json; charset=utf-8", status.headers().get("content-type"));
            assertSameShape(sample("status-response.json"), status.json());
            assertEquals(paired.json().getAsJsonObject("server"),
                    status.json().getAsJsonObject("server"));

            f.core.recordMsg(SAM, ALEX, "你要上線嗎", "game");
            f.awaitEvents(token, 1);
            assertSameShape(sample("events-response.json"),
                    f.get("/api/v1/events", token).json());
        }
    }

    @Test
    void chatIsShownStoredAndAnsweredWithoutABody() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            Response response = f.chat(token, "Almost home");
            assertEquals(202, response.status(), response.body());
            assertEquals("", response.body());
            assertEquals(List.of("Alex: Almost home"), f.game.broadcasts);
            Event event = f.awaitEvents(token, 1).get(0);
            assertEquals(EventType.CHAT, event.type());
            assertEquals(ALEX, event.player());
            assertEquals("Almost home", event.text());
            assertEquals("app", event.source());
        }
    }

    @Test
    void outdatedNameCannotSendUntilPlayerRenames() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            PlayerRef other = new PlayerRef(UUID.randomUUID(), "Alex");
            f.core.devices().rename(other);
            f.game.online.add(other);
            f.game.online.add(SAM);

            Response chat = f.chat(token, "hi");
            Response msg = f.msg(token, "Sam", "psst");
            assertError(400, "bad_request", chat);
            assertError(400, "bad_request", msg);
            // More than the limit, which a refused message must not use up.
            for (int i = 0; i < 6; i++) {
                assertError(400, "bad_request", f.chat(token, "hi"));
            }
            assertEquals(List.of(), f.game.broadcasts);
            assertEquals(List.of(), f.game.deliveries);
            assertEquals(200, f.get("/api/v1/status", token).status());
            assertEquals(200, f.get("/api/v1/events", token).status());
            Sse stream = f.stream(token, "");
            assertEquals(200, stream.status);
            f.record("marker");
            assertEquals("marker", stream.next().text());
            assertEquals(List.of("marker"), f.awaitEvents(token, 1).stream()
                    .map(Event::text).toList());

            PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
            f.core.devices().rename(renamed);
            assertEquals(202, f.chat(token, "hi").status());
            assertEquals(202, f.msg(token, "Sam", "psst").status());
            assertEquals(List.of("Robin: hi"), f.game.broadcasts);
            assertEquals(List.of("Robin -> Sam: psst"), f.game.deliveries);
            List<Event> events = f.awaitEvents(token, 3);
            assertEquals(renamed, events.get(0).player());
            assertEquals(renamed, events.get(1).player());
            for (int i = 0; i < 3; i++) {
                assertEquals(202, f.chat(token, "again").status());
            }
        }
    }

    @Test
    void theSenderHasTheirCurrentName() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.core.devices().rename(new PlayerRef(ALEX.uuid(), "Robin"));
            assertEquals(202, f.chat(token, "hi").status());
            assertEquals(List.of("Robin: hi"), f.game.broadcasts);
        }
    }

    @Test
    void msgToAnOnlinePlayerIsDeliveredAndStored() throws Exception {
        try (Fixture f = fixture()) {
            f.game.online.add(SAM);
            String token = f.pair(ALEX);
            assertEquals(202, f.msg(token, "sAM", "soon").status());
            assertEquals(List.of("Alex -> Sam: soon"), f.game.deliveries);
            assertEquals(List.of(), f.game.broadcasts);
            Event event = f.awaitEvents(token, 1).get(0);
            assertEquals(EventType.MSG, event.type());
            assertEquals(ALEX, event.player());
            assertEquals(SAM, event.to());
            assertEquals("app", event.source());
        }
    }

    @Test
    void msgToAPairedOfflinePlayerIsOnlyStored() throws Exception {
        try (Fixture f = fixture()) {
            String sam = f.pair(SAM);
            String alex = f.pair(ALEX);
            assertEquals(202, f.msg(alex, "sam", "later").status());
            assertEquals(List.of(), f.game.deliveries);
            assertEquals("later", f.awaitEvents(sam, 1).get(0).text());
        }
    }

    @Test
    void msgPrefersTheOnlinePlayerWithThatName() throws Exception {
        try (Fixture f = fixture()) {
            f.pair(SAM);
            PlayerRef other = new PlayerRef(UUID.randomUUID(), "Sam");
            f.game.online.add(other);
            String alex = f.pair(ALEX);
            assertEquals(202, f.msg(alex, "Sam", "hi").status());
            assertEquals(other, f.awaitEvents(alex, 1).get(0).to());
            assertEquals(1, f.game.deliveries.size());
        }
    }

    @Test
    void msgToNobodyOrToYourself() throws Exception {
        try (Fixture f = fixture()) {
            f.game.online.add(ALEX);
            String token = f.pair(ALEX);
            assertError(404, "unknown_player", f.msg(token, "Nobody", "hi"));
            assertError(400, "bad_request", f.msg(token, "alex", "hi"));
            assertError(400, "bad_request", f.msg(token, "", "hi"));
            assertEquals(List.of(), f.game.deliveries);
        }
    }

    @Test
    void msgBetweenOtherPlayersIsNeverSentToYou() throws Exception {
        try (Fixture f = fixture()) {
            String kim = f.pair(KIM);
            String sam = f.pair(SAM);
            String alex = f.pair(ALEX);
            assertEquals(202, f.msg(alex, "Sam", "secret").status());
            f.record("public");
            assertEquals(List.of("public", "secret"),
                    f.awaitEvents(sam, 2).stream().map(Event::text).toList());
            assertEquals(List.of("public"),
                    f.events(kim, "").stream().map(Event::text).toList());
        }
    }

    @Test
    void recordMsgKeepsOnlyWhatConcernsAPairedPlayer() throws Exception {
        try (Fixture f = fixture()) {
            String alex = f.pair(ALEX);
            f.core.recordMsg(SAM, KIM, "nobody paired", "game");
            f.core.recordMsg(ALEX, ALEX, "to myself", "game");
            f.core.recordMsg(ALEX, KIM, "from paired", "game");
            f.core.recordMsg(SAM, ALEX, "to paired", "game");
            assertEquals(List.of("to paired", "from paired"),
                    f.awaitEvents(alex, 2).stream().map(Event::text).toList());
            f.core.close();
            try (var files = Files.list(dir.resolve("events"))) {
                for (Path file : files.toList()) {
                    String content = Files.readString(file);
                    assertFalse(content.contains("nobody paired"), content);
                    assertFalse(content.contains("to myself"), content);
                }
            }
        }
    }

    @Test
    void findPaired() throws Exception {
        try (Fixture f = fixture()) {
            f.pair(ALEX);
            assertEquals(ALEX, f.core.findPaired("alex").orElseThrow());
            assertTrue(f.core.findPaired("Sam").isEmpty());
        }
    }

    @Test
    void deletingTheDeviceRevokesItsToken() throws Exception {
        try (Fixture f = fixture()) {
            String phone = f.pair(ALEX);
            String tablet = f.pair(ALEX);
            Response response = request(f.port, "DELETE", "/api/v1/device", auth(phone), null);
            assertEquals(204, response.status());
            assertError(401, "unauthorized", f.get("/api/v1/status", phone));
            assertEquals(200, f.get("/api/v1/status", tablet).status());
        }
    }

    @Test
    void anOldTokenIsRevokedByItsHash() throws Exception {
        try (Fixture f = fixture()) {
            String old = f.pair(ALEX);
            String now = f.pair(ALEX);
            // The phone may have changed to another player.
            String other = f.pair(SAM);
            for (String token : List.of(old, other)) {
                String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                        .digest(token.getBytes(StandardCharsets.UTF_8)));
                byte[] body = ("{\"tokenHash\":\"" + hash + "\"}").getBytes(StandardCharsets.UTF_8);
                assertEquals(200, f.get("/api/v1/status", token).status());
                // Again, as the first answer can be lost.
                for (int i = 0; i < 2; i++) {
                    assertEquals(204, request(f.port, "POST", "/api/v1/device/revoke",
                            auth(now), body).status());
                    assertError(401, "unauthorized", f.get("/api/v1/status", token));
                }
            }
            assertEquals(200, f.get("/api/v1/status", now).status());
        }
    }

    @Test
    void onlyAHashRevokes() throws Exception {
        try (Fixture f = fixture()) {
            String old = f.pair(ALEX);
            String now = f.pair(ALEX);
            for (String wrong : List.of("{}", "{\"tokenHash\":\"" + old + "\"}",
                    "{\"tokenHash\":\"\"}", "{\"tokenHash\":\"" + "A".repeat(64) + "\"}",
                    "{\"tokenHash\":\"" + "a".repeat(65) + "\"}", "{\"tokenHash\":1}")) {
                assertError(400, "bad_request", request(f.port, "POST", "/api/v1/device/revoke",
                        auth(now), wrong.getBytes(StandardCharsets.UTF_8)));
            }
            byte[] sample = Files.readAllBytes(Path.of(
                    System.getProperty("waypost.samples"), "device-revoke-request.json"));
            assertEquals(204, request(f.port, "POST", "/api/v1/device/revoke",
                    auth(now), sample).status());
            assertEquals(200, f.get("/api/v1/status", old).status());
        }
    }

    private static final List<String[]> AUTHENTICATED = List.of(
            new String[] {"GET", "/api/v1/status"},
            new String[] {"GET", "/api/v1/events?limit=x"},
            new String[] {"GET", "/api/v1/stream?after=x"},
            new String[] {"POST", "/api/v1/chat"},
            new String[] {"POST", "/api/v1/msg"},
            new String[] {"DELETE", "/api/v1/device"},
            new String[] {"POST", "/api/v1/device/revoke"});

    @Test
    void theTokenIsCheckedBeforeTheContent() throws Exception {
        try (Fixture f = fixture()) {
            String revoked = f.pair(ALEX);
            f.core.devices().revoke(ALEX.uuid(), f.core.devices().list(ALEX.uuid()).get(0).id());
            String banned = f.pair(SAM);
            f.game.banned.add(SAM.uuid());
            byte[] garbage = "{".getBytes(StandardCharsets.UTF_8);
            for (String[] endpoint : AUTHENTICATED) {
                for (Map<String, String> headers : List.of(Map.<String, String>of(),
                        auth("wrong"), auth(revoked), Map.of("Authorization", banned))) {
                    Response refused = request(f.port, endpoint[0], endpoint[1], headers, garbage);
                    assertError(401, "unauthorized", refused);
                    assertEquals(null, retryAfter(refused));
                }
                Response banished = request(f.port, endpoint[0], endpoint[1], auth(banned), garbage);
                assertError(403, "not_allowed", banished);
                assertEquals(null, retryAfter(banished));
            }
        }
    }

    @Test
    void queryNumbersAreValidated() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (String query : List.of("?limit=0", "?limit=201", "?limit=-1", "?limit=abc",
                    "?limit=", "?before=-1", "?before=1.5", "?before=99999999999999999999")) {
                assertError(400, "bad_request", f.get("/api/v1/events" + query, token));
            }
            for (String query : List.of("?after=-1", "?after=x")) {
                assertError(400, "bad_request", f.get("/api/v1/stream" + query, token));
            }
            for (int i = 1; i <= 60; i++) {
                f.record("event " + i);
            }
            f.awaitEvents(token, 60);
            assertEquals(50, f.events(token, "").size());
            assertEquals(List.of(3L, 2L), f.events(token, "?before=4&limit=2").stream()
                    .map(Event::seq).toList());
            assertEquals(60, f.events(token, "?limit=200").size());
        }
    }

    @Test
    void messageTextIsCleanedThenChecked() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            assertEquals(202, f.chat(token, "§cone\r\ntwo\t\u0000\u0085\u2028three").status());
            assertEquals(List.of("Alex: conetwothree"), f.game.broadcasts);
            assertError(400, "bad_request", f.chat(token, "   "));
            assertError(400, "bad_request", f.chat(token, "§\n"));
            assertError(400, "bad_request", f.post("/api/v1/chat", token, "{"));
            assertError(400, "bad_request", f.post("/api/v1/chat", token, "[]"));
            assertError(400, "bad_request", f.post("/api/v1/chat", token, "{\"text\":5}"));
            assertError(400, "bad_request", f.post("/api/v1/chat", token, ""));
            assertError(400, "bad_request", f.post("/api/v1/chat", token, "[".repeat(16_000)));
            assertError(400, "bad_request", f.post("/api/v1/msg", token, "{\"text\":\"hi\"}"));
            assertError(413, "too_long", f.chat(token, "a".repeat(257)));
            // UTF-16 units, so an emoji is two.
            assertError(413, "too_long", f.chat(token, "\uD83D\uDE00".repeat(129)));
            assertEquals(202, f.chat(token, "\uD83D\uDE00".repeat(128)).status());
            assertEquals(202, f.chat(token, "a".repeat(256) + "\n§").status());
        }
    }

    @Test
    void deviceNameIsCleanedThenChecked() throws Exception {
        try (Fixture f = fixture()) {
            String code = f.pairCode(ALEX);
            assertError(400, "bad_request", f.claim(code, ""));
            assertError(400, "bad_request", f.claim(code, "§\n"));
            assertError(400, "bad_request", f.claim(code, "a".repeat(65)));
            assertError(400, "bad_request",
                    f.post("/api/v1/pair", null, "{\"code\":\"" + code + "\"}"));
            assertEquals(200, f.claim(code, "§" + "a".repeat(64) + "\n").status());
            assertEquals("a".repeat(64), f.core.devices().list(ALEX.uuid()).get(0).name());
        }
    }

    @Test
    void aDeclaredLengthOver16KBIsRefusedWithoutReadingIt() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            try (Socket socket = connect(f.port)) {
                Support.send(socket, "POST /api/v1/chat HTTP/1.1\r\nHost: localhost\r\n"
                        + "Authorization: Bearer " + token + "\r\nContent-Length: 1000000\r\n\r\n",
                        null);
                long start = System.nanoTime();
                assertError(413, "too_long", Support.read(socket.getInputStream(), false));
                assertTrue(System.nanoTime() - start < Duration.ofSeconds(2).toNanos());
            }
        }
    }

    @Test
    void aChunkedBodyOver16KBIsRefused() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            try (Socket socket = connect(f.port)) {
                String chunk = "1000\r\n" + " ".repeat(4096) + "\r\n";
                Support.send(socket, "POST /api/v1/chat HTTP/1.1\r\nHost: localhost\r\n"
                        + "Authorization: Bearer " + token + "\r\nTransfer-Encoding: chunked\r\n\r\n"
                        + chunk.repeat(5) + "0\r\n\r\n", null);
                assertError(413, "too_long", Support.read(socket.getInputStream(), false));
            }
        }
    }

    /** More slow senders than there are threads, so one that stays stuck would be noticed. */
    @Test
    void slowSendersAreDisconnected() throws Exception {
        WaypostServer.Tuning quick = new WaypostServer.Tuning(java.time.Clock.systemUTC(),
                Duration.ofMillis(100), Duration.ofMillis(500), Duration.ofSeconds(1),
                Duration.ofDays(1), () -> {}, 1000);
        try (Fixture f = new Fixture(dir, Support.PUBLIC_URL, quick)) {
            String token = f.pair(ALEX);
            String head = "POST /api/v1/chat HTTP/1.1\r\nHost: localhost\r\n"
                    + "Authorization: Bearer " + token + "\r\n";
            List<String> unfinished = List.of(
                    head + "Content-Length: 100\r\n\r\n{\"te",
                    head + "Transfer-Encoding: chunked\r\n\r\n5\r\n{\"",
                    head,
                    // Refused at once, but the rest of the body never arrives.
                    "POST /api/v1/chat HTTP/1.1\r\nHost: localhost\r\nContent-Length: 100\r\n\r\n");
            List<Socket> sockets = new ArrayList<>();
            try {
                for (int i = 0; i < 20; i++) {
                    Socket socket = connect(f.port);
                    sockets.add(socket);
                    Support.send(socket, unfinished.get(i % unfinished.size()), null);
                }
                for (Socket socket : sockets) {
                    drain(socket);
                }
                assertEquals(200, f.get("/api/v1/status", token).status());
                assertEquals(List.of(), f.game.broadcasts);
            } finally {
                for (Socket socket : sockets) {
                    socket.close();
                }
            }
        }
    }

    /** Returns when the server closes the connection; the socket timeout fails the test. */
    private static void drain(Socket socket) throws IOException {
        try {
            socket.getInputStream().readAllBytes();
        } catch (java.net.SocketException e) {
            // Reset is as good as closed.
        }
    }

    /** Requests without a token, whose bodies never arrive, must not use up the threads. */
    @Test
    void unfinishedRequestsFromStrangersDoNotDelayPairedPhones() throws Exception {
        // One byte of a declared length, and more than the size limit of a chunk that never ends.
        String declared = "Content-Length: 100\r\n\r\n{";
        String chunked = "Transfer-Encoding: chunked\r\n\r\n4002\r\n" + "a".repeat(16_386);
        for (String[] sent : new String[][] {
                {"/api/v1/pair", declared}, {"/api/v1/chat", declared},
                {"/api/v1/pair", chunked}, {"/api/v1/chat", chunked}}) {
            String path = sent[0];
            boolean inChunks = sent[1].equals(chunked);
            try (Fixture f = fixture()) {
                String token = f.pair(ALEX);
                List<Socket> sockets = new ArrayList<>();
                try {
                    for (int i = 0; i < 40; i++) {
                        Socket socket = connect(f.port);
                        sockets.add(socket);
                        Support.send(socket,
                                "POST " + path + " HTTP/1.1\r\nHost: localhost\r\n" + sent[1],
                                null);
                    }
                    Thread.sleep(200);
                    long start = System.nanoTime();
                    assertEquals(200, f.get("/api/v1/status", token).status());
                    long took = System.nanoTime() - start;
                    assertTrue(took < Duration.ofSeconds(1).toNanos(),
                            path + (inChunks ? " in chunks " : " ") + Duration.ofNanos(took));
                    // The last one is past any limit, so its answer does not wait for the body.
                    // Not so in chunks: what is left unread can reset the connection.
                    if (!inChunks) {
                        int expected = path.endsWith("pair") ? 429 : 401;
                        Response last = Support.read(sockets.get(39).getInputStream(), false);
                        assertEquals(expected, last.status());
                        // Nobody knows when a place to read a pairing is free again.
                        assertEquals(null, retryAfter(last));
                    }
                } finally {
                    for (Socket socket : sockets) {
                        socket.close();
                    }
                }
                // The places are free again once the senders are gone.
                String code = f.pairCode(SAM);
                int status = f.claim(code, "Phone").status();
                for (int i = 0; i < 100 && status == 429; i++) {
                    Thread.sleep(50);
                    status = f.claim(code, "Phone").status();
                }
                assertEquals(200, status);
            }
        }
    }

    @Test
    void onlyStrictJsonIsAccepted() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (String body : List.of("{text:hi}", "{'text':'hi'}", "{\"text\":hi}",
                    "{\"text\":\"hi\"} x", "{\"text\":\"hi\"}{}", "{\"text\":\"hi\",}",
                    "{\"text\":\"hi\";\"a\":1}", "/* */{\"text\":\"hi\"}",
                    "{\"text\":\"hi\"", "{\"text\":\"hi\",\"a\":[1}",
                    "[".repeat(16_000), "{\"a\":" + "[".repeat(16_000),
                    "{\"text\":" + "[".repeat(8_000) + "]".repeat(8_000) + "}")) {
                assertError(400, "bad_request", f.post("/api/v1/chat", token, body));
            }
            assertEquals(List.of(), f.game.broadcasts);
            // Unknown fields are ignored, whatever their value.
            assertEquals(202, f.post("/api/v1/chat", token,
                    " {\"a\":[{\"b\":null},1.5,true],\"text\":\"hi\"}\n").status());
            assertEquals(List.of("Alex: hi"), f.game.broadcasts);
        }
    }

    /** A request that is still being handled when the server stops is not a failure to report. */
    @Test
    void closingDuringARequestLogsNoError() throws Exception {
        for (boolean outlastsClose : new boolean[] {false, true}) {
            Fixture f = new Fixture(dir.resolve("" + outlastsClose));
            String token = f.pair(ALEX);
            CountDownLatch handling = new CountDownLatch(1);
            CountDownLatch release = new CountDownLatch(1);
            f.game.beforeBroadcast = () -> {
                handling.countDown();
                awaitDespiteInterrupts(release);
            };
            String log = logOf(() -> {
                Thread phone = new Thread(() -> {
                    try {
                        f.chat(token, "hi");
                    } catch (IOException e) {
                        // The server closed the connection.
                    }
                });
                phone.start();
                assertTrue(handling.await(10, TimeUnit.SECONDS));
                Thread closer = new Thread(f.core::close);
                closer.start();
                if (outlastsClose) {
                    closer.join();
                } else {
                    await(() -> Arrays.stream(closer.getStackTrace())
                            .anyMatch(frame -> frame.getMethodName().equals("awaitTermination")));
                }
                release.countDown();
                closer.join();
                phone.join();
                await(() -> !hasThreads());
            });
            assertFalse(log.contains("ERROR"), log);
            f.close();
        }
    }

    private static void awaitDespiteInterrupts(CountDownLatch latch) {
        boolean interrupted = false;
        while (true) {
            try {
                latch.await(20, TimeUnit.SECONDS);
                break;
            } catch (InterruptedException e) {
                interrupted = true;
            }
        }
        if (interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    @Test
    void fiveMessagesInTenSecondsForChatAndMsgTogether() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String other = f.pair(SAM);
            for (int i = 0; i < 10; i++) {
                assertEquals(400, f.chat(token, " ").status());
                assertEquals(413, f.chat(token, "a".repeat(257)).status());
                assertEquals(400, f.msg(token, "Alex", "hi").status());
            }
            assertEquals(202, f.chat(token, "1").status());
            assertEquals(202, f.chat(token, "2").status());
            assertEquals(202, f.msg(token, "Sam", "3").status());
            assertEquals(404, f.msg(token, "Nobody", "4").status());
            assertEquals(404, f.msg(token, "Nobody", "5").status());
            assertError(429, "rate_limited", f.chat(token, "6"));
            assertError(429, "rate_limited", f.msg(token, "Sam", "6"));
            assertEquals(202, f.chat(other, "another device").status());
            f.clock.advance(Duration.ofSeconds(10));
            assertEquals(202, f.chat(token, "7").status());
        }
    }

    @Test
    void aRefusedMessageSaysHowManySecondsToWait() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            f.clock.freeze();
            assertEquals(202, f.chat(token, "1").status());
            f.clock.advance(Duration.ofSeconds(3));
            for (int i = 2; i <= 5; i++) {
                assertEquals(202, f.chat(token, "" + i).status());
            }
            // The first one leaves the window in 7 seconds.
            Response refused = f.chat(token, "6");
            assertError(429, "rate_limited", refused);
            assertEquals("7", retryAfter(refused));
            f.clock.advance(Duration.ofMillis(6_001));
            assertEquals("1", retryAfter(f.msg(token, "Sam", "6")));
            f.clock.advance(Duration.ofMillis(999));
            assertEquals(202, f.chat(token, "6").status());
        }
    }

    @Test
    void refusedPairingsSayHowManySecondsToWait() throws Exception {
        try (Fixture f = fixture()) {
            String code = f.pairCode(ALEX);
            f.clock.freeze();
            for (int i = 0; i < 10; i++) {
                Response wrong = f.claim("11111111", "Phone");
                assertError(410, "code_expired", wrong);
                assertEquals(null, retryAfter(wrong));
            }
            f.clock.advance(Duration.ofMillis(500));
            Response refused = f.claim("11111111", "Phone");
            assertError(429, "rate_limited", refused);
            assertEquals("60", retryAfter(refused));
            f.clock.advance(Duration.ofSeconds(59));
            Response right = f.claim(code, "Phone");
            assertError(429, "rate_limited", right);
            assertEquals("1", retryAfter(right));
            f.clock.advance(Duration.ofSeconds(1));
            assertEquals(200, f.claim(code, "Phone").status());
        }
    }

    @Test
    void tooManyStreamsDoNotSayWhenToRetry() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (int i = 0; i < 64; i++) {
                assertEquals(200, f.stream(token, "").status);
            }
            Response refused = f.get("/api/v1/stream", token);
            assertError(429, "rate_limited", refused);
            assertEquals(null, retryAfter(refused));
        }
    }

    @Test
    void theEleventhFailedPairingIsRefused() throws Exception {
        try (Fixture f = fixture()) {
            String code = f.pairCode(ALEX);
            for (int i = 0; i < 20; i++) {
                assertError(400, "bad_request", f.post("/api/v1/pair", null, "{}"));
            }
            for (int i = 0; i < 10; i++) {
                assertError(410, "code_expired", f.claim("11111111", "Phone"));
            }
            assertError(429, "rate_limited", f.claim("11111111", "Phone"));
            // Even the right code, or guessing would go on.
            assertError(429, "rate_limited", f.claim(code, "Phone"));
            f.clock.advance(Duration.ofMinutes(1));
            assertEquals(200, f.claim(code, "Phone").status());
        }
    }

    @Test
    void manyWrongCodesAtOnceStillOnlyGetTenTries() throws Exception {
        try (Fixture f = fixture()) {
            f.clock.delayInRequests = 10;
            ExecutorService threads = Executors.newFixedThreadPool(50);
            try {
                CyclicBarrier start = new CyclicBarrier(50);
                List<Future<Integer>> results = new ArrayList<>();
                for (int i = 0; i < 50; i++) {
                    results.add(threads.submit(() -> {
                        start.await(30, TimeUnit.SECONDS);
                        return f.claim("11111111", "Phone").status();
                    }));
                }
                List<Integer> statuses = new ArrayList<>();
                for (Future<Integer> result : results) {
                    statuses.add(result.get(30, TimeUnit.SECONDS));
                }
                assertEquals(10, statuses.stream().filter(s -> s == 410).count(), "" + statuses);
                assertEquals(40, statuses.stream().filter(s -> s == 429).count(), "" + statuses);
            } finally {
                threads.shutdownNow();
            }
        }
    }

    @Test
    void worksWithAndWithoutThePathOfThePublicAddress() throws Exception {
        try (Fixture f = new Fixture(dir, "https://a.example/x", null)) {
            assertTrue(f.core.createPairLink(ALEX).startsWith("https://a.example/x/pair/"));
            String token = f.pair(ALEX);
            assertEquals(200, f.get("/api/v1/status", token).status());
            assertEquals(200, f.get("/x/api/v1/status", token).status());
            String page = f.pairPath(SAM);
            assertEquals(200, f.get(page, null).status());
            assertEquals(200, f.get("/x" + page, null).status());
            assertError(404, "not_found", f.get("/y/api/v1/status", token));
            assertError(404, "not_found", f.get("/x/x/api/v1/status", token));
        }
    }

    @Test
    void unknownPathsAndWrongMethods() throws Exception {
        try (Fixture f = fixture()) {
            for (String path : List.of("/", "/api/v1", "/api/v1/status/", "/api/v1/nothing",
                    "/api/v2/status", "/pair", "/pair/", "/pair/a/b")) {
                assertError(404, "not_found", f.get(path, null));
            }
            for (String[] wrong : List.of(new String[] {"POST", "/api/v1/status"},
                    new String[] {"GET", "/api/v1/chat"}, new String[] {"GET", "/api/v1/pair"},
                    new String[] {"GET", "/api/v1/device"}, new String[] {"POST", "/pair/abc"},
                    new String[] {"DELETE", "/api/v1/events"})) {
                assertError(405, "method_not_allowed",
                        request(f.port, wrong[0], wrong[1], Map.of(), null));
            }
            assertEquals(405, request(f.port, "HEAD", "/api/v1/status", Map.of(), null).status());
        }
    }

    private static String logOf(ThrowingRunnable action) throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        PrintStream original = System.err;
        System.setErr(new PrintStream(bytes, true, StandardCharsets.UTF_8));
        try {
            action.run();
        } finally {
            System.setErr(original);
        }
        return bytes.toString(StandardCharsets.UTF_8);
    }

    private interface ThrowingRunnable {
        void run() throws Exception;
    }

    @Test
    void anyFailureAnswers500AndLogsNoSecrets() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String path = f.pairPath(SAM);
            String code = Support.codeOn(f.get(path, null).body());
            String log = logOf(() -> {
                for (Throwable failure : List.of(
                        new IllegalStateException("private words " + token),
                        new AssertionError("private words " + token))) {
                    f.game.failure = failure;
                    assertError(500, "internal", f.chat(token, "private words"));
                    assertError(500, "internal", f.get("/api/v1/status", token));
                    assertError(500, "internal", f.get(path, null));
                }
                f.game.failure = null;
                // Saving the new device fails: the temporary file cannot be opened over a folder.
                Path blocker = Files.createDirectories(dir.resolve("devices.json.tmp").resolve("x"));
                assertError(500, "internal", f.claim(code, "Phone"));
                Files.delete(blocker);
                Files.delete(blocker.getParent());
            });
            assertTrue(log.contains("IllegalStateException"), log);
            assertTrue(log.contains("AssertionError"), log);
            assertTrue(log.contains("UncheckedIOException"), log);
            for (String secret : List.of(token, code, path.substring(6), "private words")) {
                assertFalse(log.contains(secret), log);
            }
            assertEquals(200, f.claim(code, "Phone").status());
        }
    }

    @Test
    void noPairLinkWithoutAPublicAddress() throws Exception {
        try (Fixture f = new Fixture(dir, "", null)) {
            IllegalStateException e =
                    assertThrows(IllegalStateException.class, () -> f.core.createPairLink(ALEX));
            assertEquals(config("").pairingProblem().orElseThrow(), e.getMessage());
            assertError(404, "not_found", f.get("/x", null));
        }
    }

    @Test
    void theServerIdStaysAndABrokenOneIsReplaced() throws Exception {
        Path file = dir.resolve("server-id");
        String first = serverId();
        assertEquals(first, Files.readString(file).trim());
        assertEquals(first, UUID.fromString(first).toString());
        assertEquals(first, serverId());
        for (byte[] broken : List.of("not an id".getBytes(StandardCharsets.UTF_8),
                new byte[] {(byte) 0xff, (byte) 0xfe}, new byte[0],
                "1-1-1-1-1".getBytes(StandardCharsets.UTF_8))) {
            Files.write(file, broken);
            String[] id = new String[1];
            String log = logOf(() -> id[0] = serverId());
            assertTrue(log.contains("server-id"), log);
            assertEquals(id[0], Files.readString(file).trim());
            assertEquals(id[0], UUID.fromString(id[0]).toString());
        }
    }

    private String serverId() throws IOException {
        try (Fixture f = fixture()) {
            return f.get("/api/v1/status", f.pair(ALEX)).json()
                    .getAsJsonObject("server").get("id").getAsString();
        }
    }

    private void startsAfterAll() throws IOException {
        try (Fixture f = fixture()) {
            assertTrue(f.port > 0);
        }
    }

    private static boolean hasThreads() {
        return Thread.getAllStackTraces().keySet().stream().anyMatch(t -> t.isAlive()
                && (t.getName().startsWith("waypost-") || t.getName().equals("HTTP-Dispatcher")));
    }

    private void assertStartFails(WaypostConfig config) throws Exception {
        await(() -> !hasThreads());
        assertThrows(IOException.class,
                () -> WaypostCore.start(dir, config, new Support.FakeGame()).close());
        await(() -> !hasThreads());
    }

    @Test
    void startFailsCleanlyWhenThePortIsTaken() throws Exception {
        try (ServerSocket taken =
                new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))) {
            assertStartFails(new WaypostConfig("", "127.0.0.1", taken.getLocalPort(), 30, ""));
        }
        startsAfterAll();
    }

    @Test
    void startFailsCleanlyWhenBindCannotBeResolved() throws Exception {
        assertStartFails(new WaypostConfig("", "no-such-host.invalid", 0, 30, ""));
        startsAfterAll();
    }

    @Test
    void startFailsCleanlyWhenAFileCannotBeOpened() throws Exception {
        for (String name : List.of("devices.json", "server-id")) {
            // The previous round started once, which created the file.
            Files.deleteIfExists(dir.resolve(name));
            Path blocker = Files.createDirectories(dir.resolve(name).resolve("x"));
            assertStartFails(config(""));
            Files.delete(blocker);
            Files.delete(blocker.getParent());
            startsAfterAll();
        }
        Path other = dir.resolve("other");
        Files.createDirectories(other);
        Files.writeString(other.resolve("events"), "a file where a folder belongs");
        assertThrows(IOException.class,
                () -> WaypostCore.start(other, config(""), new Support.FakeGame()).close());
    }

    @Test
    void closingTwiceStopsEverything() throws Exception {
        await(() -> !hasThreads());
        Fixture f = fixture();
        String token = f.pair(ALEX);
        Sse stream = f.stream(token, "");
        assertEquals(200, f.get("/api/v1/status", token).status());
        Thread.getAllStackTraces().keySet().stream()
                .filter(t -> t.getName().startsWith("waypost-")
                        || t.getName().equals("HTTP-Dispatcher"))
                .forEach(t -> assertTrue(t.isDaemon(), t.getName()));
        f.core.record(new Event(0, System.currentTimeMillis(), EventType.SERVER_STOP,
                null, null, null, null, null, null));
        f.core.close();
        f.core.close();
        assertEquals(EventType.SERVER_STOP, stream.next().type());
        stream.awaitEnd();
        assertThrows(IOException.class, () -> connect(f.port).close());
        await(() -> !hasThreads());
        assertDoesNotThrow(() -> {
            f.record("late");
            f.core.recordMsg(ALEX, SAM, "late", "game");
            f.core.record(null);
            f.core.recordMsg(null, null, null, null);
            f.core.findPaired(null);
        });
        f.close();
    }

    @Test
    void expiredEventsAreDeletedAtStartAndAgainLaterEvenAfterAFailure() throws Exception {
        LocalDate old = LocalDate.now(ZoneOffset.UTC).minusDays(40);
        Path events = Files.createDirectories(dir.resolve("events"));
        Path first = Files.writeString(events.resolve("events-" + old + ".jsonl"), "");
        AtomicInteger runs = new AtomicInteger();
        WaypostServer.Tuning tuning = new WaypostServer.Tuning(java.time.Clock.systemUTC(),
                Duration.ofMillis(100), Duration.ofSeconds(3), Duration.ofSeconds(1),
                Duration.ofMillis(100), () -> {
                    if (runs.incrementAndGet() == 2) {
                        throw new IllegalStateException("cleanup failed");
                    }
                }, 1000);
        try (Fixture f = new Fixture(dir, "", tuning)) {
            await(() -> !Files.exists(first));
            await(() -> runs.get() >= 3);
            Path second = Files.writeString(events.resolve("private-" + old + ".jsonl"), "");
            await(() -> !Files.exists(second));
            assertTrue(f.port > 0);
        }
    }

    @Test
    void skinsAreSentAsTheSampleShowsThem() throws Exception {
        JsonObject expected = sample("skins-response.json").getAsJsonObject();
        List<String> players = new ArrayList<>(expected.getAsJsonObject("skins").keySet());
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            // The sample has the skins of the two real values.
            Response response = f.see(token, Map.of(
                    UUID.fromString(players.get(0)), Support.textures(2),
                    UUID.fromString(players.get(1)), Support.textures(1)));

            assertEquals(200, response.status(), response.body());
            assertEquals(expected, JsonParser.parseString(response.body()));
            assertEquals("application/json; charset=utf-8", response.headers().get("content-type"));
            assertTrue(response.headers().get("etag").matches("\"[0-9a-f]{64}\""));
        }
    }

    @Test
    void anUnchangedListIsNotSentAgain() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            String etag = f.see(token, Map.of(ALEX.uuid(), Support.textures(1)))
                    .headers().get("etag");

            for (String header : List.of(etag, "W/" + etag, "\"other\", W/" + etag, "*")) {
                Response same = f.skins(token, header);
                assertEquals(304, same.status(), header);
                assertEquals("", same.body());
                assertEquals(etag, same.headers().get("etag"));
            }
            assertEquals(200, f.skins(token, "\"other\"").status());

            f.see(token, Map.of(ALEX.uuid(), Support.textures(2)));
            Response changed = f.skins(token, etag);
            assertEquals(200, changed.status());
            assertFalse(etag.equals(changed.headers().get("etag")));
        }
    }

    @Test
    void theTagIsTheSameAfterARestart() throws Exception {
        String etag;
        String token;
        try (Fixture f = fixture()) {
            token = f.pair(ALEX);
            etag = f.see(token, Map.of(ALEX.uuid(), Support.textures(1))).headers().get("etag");
        }
        try (Fixture f = fixture()) {
            assertEquals(304, f.skins(token, etag).status());
        }
    }

    @Test
    void skinsNeedAToken() throws Exception {
        try (Fixture f = fixture()) {
            assertError(401, "unauthorized", f.get("/api/v1/skins", null));
            assertError(401, "unauthorized", f.skins("wrong", "*"));
            String token = f.pair(ALEX);
            f.game.banned.add(ALEX.uuid());
            assertError(403, "not_allowed", f.get("/api/v1/skins", token));
            f.game.banned.clear();
            assertError(405, "method_not_allowed", f.post("/api/v1/skins", token, "{}"));
        }
    }
}
