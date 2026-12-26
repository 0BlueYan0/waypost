package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.SAM;
import static waypost.common.http.Support.await;

import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.push.FakeBark;
import waypost.common.push.PushStore;

class PushTest {
    private static final Path SAMPLES = Path.of(System.getProperty("waypost.samples"));

    @TempDir
    Path dir;

    private FakeBark bark;
    private Support.Fixture server;

    @BeforeEach
    void start() throws IOException {
        bark = new FakeBark();
        server = new Support.Fixture(dir, bark.client());
    }

    @AfterEach
    void stop() throws IOException {
        server.close();
        bark.close();
    }

    private static JsonObject sample(String name) throws IOException {
        return JsonParser.parseString(Files.readString(SAMPLES.resolve(name))).getAsJsonObject();
    }

    private JsonObject request(String key) throws IOException {
        JsonObject body = sample("push-request.json");
        body.addProperty("url", bark.url(key));
        return body;
    }

    private Support.Response put(String token, JsonObject body) throws IOException {
        return server.call("PUT", "/api/v1/push", token, body.toString());
    }

    private Support.Response test(String token, JsonObject body) throws IOException {
        return server.post("/api/v1/push/test", token, body.toString());
    }

    private JsonObject state(String token) throws IOException {
        Support.Response response = server.get("/api/v1/push", token);
        assertEquals(200, response.status(), response.body());
        return response.json();
    }

    @Test
    void answersLikeTheSamples() throws IOException {
        String token = server.pair(ALEX);
        assertEquals(sample("push-off-response.json"), state(token));
        assertEquals(204, put(token, request("AbCdEf123456")).status());
        JsonObject expected = sample("push-response.json");
        expected.addProperty("url", bark.url("AbCdEf123456"));
        assertEquals(expected, state(token));
        assertEquals(204, server.call("DELETE", "/api/v1/push", token, null).status());
        assertEquals(204, server.call("DELETE", "/api/v1/push", token, null).status());
        assertEquals(sample("push-off-response.json"), state(token));
    }

    @Test
    void needsATokenAndTheRightMethod() throws IOException {
        String token = server.pair(ALEX);
        assertEquals(401, server.get("/api/v1/push", null).status());
        assertEquals(401, put(null, request("AbCdEf123456")).status());
        assertEquals(405, server.post("/api/v1/push", token, "{}").status());
        assertEquals(405, server.get("/api/v1/push/test", token).status());
        server.game.banned.add(ALEX.uuid());
        assertEquals(403, put(token, request("AbCdEf123456")).status());
    }

    @Test
    void withoutAnAddressTheStoredOneStays() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request("AbCdEf123456");
        body.remove("url");
        assertEquals("{\"error\":\"bad_request\"}", put(token, body).body());
        put(token, request("AbCdEf123456"));
        body.addProperty("death", true);
        assertEquals(204, put(token, body).status());
        assertEquals(bark.url("AbCdEf123456"), state(token).get("url").getAsString());
        assertTrue(state(token).get("death").getAsBoolean());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "method", "language", "msg", "mention", "follow", "death", "advancement", "followed",
    })
    void everyFieldIsNeededWithItsType(String field) throws IOException {
        String token = server.pair(ALEX);
        JsonObject missing = request("AbCdEf123456");
        missing.remove(field);
        assertEquals(400, put(token, missing).status());
        JsonObject wrong = request("AbCdEf123456");
        wrong.addProperty(field, 7);
        assertEquals("{\"error\":\"bad_request\"}", put(token, wrong).body());
    }

    /** Apps from before there were quests do not send the switch. */
    @Test
    void theSwitchForQuestsMayBeLeftOut() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request("AbCdEf123456");
        body.addProperty("quest", true);
        assertEquals(204, put(token, body).status());
        assertTrue(state(token).get("quest").getAsBoolean());
        body.remove("quest");
        assertEquals(204, put(token, body).status());
        assertFalse(state(token).get("quest").getAsBoolean());
        body.addProperty("quest", 7);
        assertEquals(400, put(token, body).status());
    }

    @Test
    void unknownMethodsAndLanguagesAreRefused() throws IOException {
        String token = server.pair(ALEX);
        for (String field : new String[] {"method", "language"}) {
            JsonObject body = request("AbCdEf123456");
            body.addProperty(field, "carrier-pigeon");
            assertEquals(400, put(token, body).status());
            assertEquals(400, test(token, body).status());
        }
        assertEquals(0, bark.requests.size());
    }

    private static JsonObject followed(String uuid, String name) {
        JsonObject player = new JsonObject();
        player.addProperty("uuid", uuid);
        player.addProperty("name", name);
        return player;
    }

    @Test
    void theFollowedListIsChecked() throws IOException {
        String token = server.pair(ALEX);
        JsonArray many = new JsonArray();
        for (int i = 0; i < 50; i++) {
            many.add(followed(java.util.UUID.randomUUID().toString(), "字".repeat(64)));
        }
        JsonObject body = request("AbCdEf123456");
        body.add("followed", many);
        assertEquals(204, put(token, body).status());
        many.add(followed(java.util.UUID.randomUUID().toString(), "one more"));
        assertEquals(400, put(token, body).status());
        for (JsonObject bad : new JsonObject[] {
                followed("1-2-3-4-5", "Sam"),
                followed(ALEX.uuid().toString(), "Alex"),
                followed(SAM.uuid().toString(), "§§"),
                followed(SAM.uuid().toString(), "a".repeat(65)),
        }) {
            JsonArray one = new JsonArray();
            one.add(bad);
            body.add("followed", one);
            assertEquals(400, put(token, body).status(), bad.toString());
        }
        JsonArray twice = new JsonArray();
        twice.add(followed(SAM.uuid().toString(), "Sam"));
        twice.add(followed(SAM.uuid().toString(), "Sam"));
        body.add("followed", twice);
        assertEquals(400, put(token, body).status());
    }

    @Test
    void addressesThatAreNotBarkAreRefused() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = request("AbCdEf123456");
        body.addProperty("url", "http://bark.example/AbCdEf123456");
        assertEquals("{\"error\":\"bad_url\"}", put(token, body).body());
        Support.Response response = test(token, body);
        assertEquals(400, response.status());
        assertEquals("{\"error\":\"bad_url\"}", response.body());
    }

    @Test
    void aTestSendsAndChangesNothing() throws IOException {
        String token = server.pair(ALEX);
        JsonObject body = sample("push-test-request.json");
        body.addProperty("url", bark.url("AbCdEf123456"));
        assertEquals(204, test(token, body).status());
        assertEquals("通知設定好了", bark.requests.get(0).body().get("body").getAsString());
        assertEquals("Example Server", bark.requests.get(0).body().get("title").getAsString());
        assertEquals("off", state(token).get("state").getAsString());
        body.remove("url");
        assertEquals("{\"error\":\"bad_request\"}", test(token, body).body());
        put(token, request("AbCdEf123456"));
        body.addProperty("language", "en");
        assertEquals(204, test(token, body).status());
        assertEquals("Notifications work", bark.requests.get(1).body().get("body").getAsString());
    }

    @Test
    void aFailedTestSaysNothingMore() throws IOException {
        String token = server.pair(ALEX);
        bark.reply("AbCdEf123456", 500, "secret of an internal service");
        Support.Response response = test(token, request("AbCdEf123456"));
        assertEquals(502, response.status());
        assertEquals("{\"error\":\"push_failed\"}", response.body());
    }

    @Test
    void fiveTestsAMinute() throws IOException {
        server.clock.freeze();
        String token = server.pair(ALEX);
        for (int i = 0; i < 5; i++) {
            assertEquals(204, test(token, request("AbCdEf123456")).status());
        }
        Support.Response response = test(token, request("AbCdEf123456"));
        assertEquals(429, response.status());
        assertEquals("60", response.headers().get("retry-after"));
    }

    @Test
    void aGoneKeyStaysFailedUntilAnAddressIsSetAgain() throws Exception {
        String token = server.pair(ALEX);
        put(token, request("AbCdEf123456"));
        bark.reply("AbCdEf123456", 400, FakeBark.textOf("/bark/no-such-key.json"));
        server.core.recordMsg(SAM, ALEX, "psst", "game");
        await(() -> {
            try {
                return state(token).get("state").getAsString().equals("failed");
            } catch (IOException e) {
                return false;
            }
        });
        bark.reply("AbCdEf123456", 200, FakeBark.OK);
        assertEquals(204, test(token, request("AbCdEf123456")).status());
        assertEquals("failed", state(token).get("state").getAsString(), "a test changes nothing");
        JsonObject body = request("AbCdEf123456");
        body.remove("url");
        assertEquals(204, put(token, body).status());
        assertEquals("failed", state(token).get("state").getAsString());
        assertEquals(204, put(token, request("AbCdEf123456")).status());
        assertEquals("on", state(token).get("state").getAsString());
    }

    @Test
    void anOldPhoneRevokedByItsHashIsSentNothing() throws Exception {
        String old = server.pair(ALEX);
        put(old, request("AbCdEf123456"));
        String now = server.pair(ALEX);
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                .digest(old.getBytes(StandardCharsets.UTF_8)));
        assertTrue(Files.readString(dir.resolve("push.json")).contains("AbCdEf123456"));
        assertEquals(204, server.post("/api/v1/device/revoke", now,
                "{\"tokenHash\":\"" + hash + "\"}").status());
        assertFalse(Files.readString(dir.resolve("push.json")).contains("AbCdEf123456"));
    }

    @Test
    void aStoredEventIsSentAndRevokingForgetsTheSettings() throws Exception {
        String token = server.pair(ALEX);
        put(token, request("AbCdEf123456"));
        server.core.recordMsg(SAM, ALEX, "psst", "game");
        await(() -> bark.requests.size() == 1);
        assertEquals("psst", bark.requests.get(0).body().get("body").getAsString());
        assertEquals("Sam", bark.requests.get(0).body().get("title").getAsString());

        assertEquals(204, server.call("DELETE", "/api/v1/device", token, null).status());
        assertFalse(Files.readString(dir.resolve("push.json")).contains("AbCdEf123456"));
    }

    @Test
    void closingDoesNotWaitForATestThatIsWaiting() throws Exception {
        String token = server.pair(ALEX);
        bark.hold = new java.util.concurrent.CountDownLatch(1);
        JsonObject body = request("AbCdEf123456");
        Thread waiting = new Thread(() -> {
            try {
                test(token, body);
            } catch (IOException e) {
                // The server closes the connection.
            }
        });
        waiting.start();
        await(() -> bark.requests.size() == 1);
        long start = System.nanoTime();
        server.close();
        long took = (System.nanoTime() - start) / 1_000_000;
        assertTrue(took < 900, "took " + took + " ms");
        waiting.join(5000);
    }

    /** What a PUT keeps of the stored settings is read under the same lock as it saves. */
    @Test
    void whatChangesWhileAPutWaitsIsKept() throws Exception {
        String token = server.pair(ALEX);
        assertEquals(204, put(token, request("AbCdEf123456")).status());
        PushStore store = server.core.pusher().store();
        JsonObject body = request("AbCdEf123456");
        body.remove("url");
        AtomicInteger status = new AtomicInteger();
        Thread putting = new Thread(() -> {
            try {
                status.set(put(token, body).status());
            } catch (IOException e) {
                throw new UncheckedIOException(e);
            }
        });
        String other = bark.url("SecondKey123");
        synchronized (store) {
            putting.start();
            await(() -> Thread.getAllStackTraces().entrySet().stream()
                    .anyMatch(thread -> thread.getKey().getState() == Thread.State.BLOCKED
                            && Arrays.stream(thread.getValue()).anyMatch(frame ->
                                    frame.getClassName().equals(PushStore.class.getName()))));
            // The address is changed and its key found to be gone, while the PUT waits.
            PushStore.Settings old = store.all().get(0);
            store.put(new PushStore.Settings(old.device(), old.player(), other, old.language(),
                    old.msg(), old.mention(), old.follow(), old.death(), old.advancement(),
                    old.quest(), old.followed(), false));
            store.markFailed(old.device(), other);
        }
        putting.join(10_000);
        assertEquals(204, status.get());
        assertEquals(other, state(token).get("url").getAsString());
        assertEquals("failed", state(token).get("state").getAsString());
    }

    @Test
    void theLogHasNeitherAddressNorMessage() throws Exception {
        String token = server.pair(ALEX);
        PrintStream before = System.err;
        ByteArrayOutputStream log = new ByteArrayOutputStream();
        System.setErr(new PrintStream(log, true, StandardCharsets.UTF_8));
        try {
            put(token, request("SecretKey123"));
            bark.reply("SecretKey123", 500, "{\"message\":\"echo SecretKey123 whisper\"}");
            server.core.recordMsg(SAM, ALEX, "whisper", "game");
            await(() -> bark.requests.size() >= 1);
            test(token, request("SecretKey123"));
            bark.reply("SecretKey123", 400,
                    "{\"code\":400,\"message\":\"device token SecretKey123\"}");
            server.core.recordMsg(SAM, ALEX, "whisper", "game");
            // The line about a gone key is written before the state changes.
            await(() -> {
                try {
                    return state(token).get("state").getAsString().equals("failed");
                } catch (IOException e) {
                    return false;
                }
            });
            server.close();
        } finally {
            System.setErr(before);
        }
        String written = log.toString(StandardCharsets.UTF_8);
        assertFalse(written.contains("SecretKey123"), written);
        assertFalse(written.contains("whisper"), written);
    }
}
