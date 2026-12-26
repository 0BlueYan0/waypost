package waypost.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParseException;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Base64;
import java.util.EnumSet;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.push.BarkClient;
import waypost.common.store.Skins;

class SamplesTest {
    private static final Path SAMPLES = Path.of(System.getProperty("waypost.samples"));

    static List<Path> eventSamples() throws IOException {
        try (Stream<Path> files = Files.list(SAMPLES)) {
            return files.filter(f -> f.getFileName().toString().startsWith("event-")).sorted().toList();
        }
    }

    @ParameterizedTest
    @MethodSource("eventSamples")
    void eventSurvivesReadAndWrite(Path sample) throws IOException {
        String json = Files.readString(sample);
        String written = Json.write(Json.readEvent(json));
        assertEquals(JsonParser.parseString(json), JsonParser.parseString(written));
        assertFalse(written.contains("\n"), "events are stored and streamed one per line");
    }

    @Test
    void everyEventTypeHasASample() throws IOException {
        Set<EventType> seen = EnumSet.noneOf(EventType.class);
        for (Path sample : eventSamples()) {
            seen.add(Json.readEvent(Files.readString(sample)).type());
        }
        assertEquals(EnumSet.allOf(EventType.class), seen);
    }

    @Test
    void eventsInResponsesAreValid() throws IOException {
        JsonObject response = JsonParser.parseString(
                Files.readString(SAMPLES.resolve("events-response.json"))).getAsJsonObject();
        response.getAsJsonArray("events").forEach(event ->
                assertEquals(event, JsonParser.parseString(Json.write(Json.readEvent(event.toString())))));
    }

    @Test
    void skinsInTheSampleAreAccepted() throws IOException {
        JsonObject skins = JsonParser.parseString(
                        Files.readString(SAMPLES.resolve("skins-response.json")))
                .getAsJsonObject().getAsJsonObject("skins");
        assertFalse(skins.entrySet().isEmpty());
        skins.entrySet().forEach(entry -> {
            UUID.fromString(entry.getKey());
            String url = "https://textures.minecraft.net/texture/" + entry.getValue().getAsString();
            String value = Base64.getEncoder().encodeToString(
                    ("{\"textures\":{\"SKIN\":{\"url\":\"" + url + "\"}}}")
                            .getBytes(StandardCharsets.UTF_8));
            assertEquals(Optional.of(entry.getValue().getAsString()), Skins.hash(value));
        });
    }

    @Test
    void playersInTheMapSampleAreOnItsMaps() throws IOException {
        JsonObject response = sample("map-response.json");
        List<String> maps = new java.util.ArrayList<>();
        response.getAsJsonArray("maps")
                .forEach(map -> maps.add(map.getAsJsonObject().get("id").getAsString()));
        assertFalse(response.getAsJsonArray("players").isEmpty());
        response.getAsJsonArray("players").forEach(element -> {
            JsonObject player = element.getAsJsonObject();
            UUID.fromString(player.get("uuid").getAsString());
            assertTrue(maps.contains(player.get("map").getAsString()));
        });
    }

    @Test
    void theMapSessionSampleLooksLikeACookie() throws IOException {
        JsonObject response = sample("map-session-response.json");
        assertTrue(response.get("cookie").getAsString().matches("[A-Za-z0-9_-]{43}"));
        assertEquals(3600, response.get("maxAge").getAsInt());
    }

    @Test
    void theAddressesInThePushSamplesAreOfBark() throws IOException {
        for (String name : List.of(
                "push-request.json", "push-response.json", "push-test-request.json")) {
            String url = sample(name).get("url").getAsString();
            assertEquals(Optional.of(url), BarkClient.address(url), name);
        }
    }

    /** Nobody could follow a sample whose parts name quests that are not there. */
    @Test
    void theQuestSamplesBelongTogether() throws IOException {
        List<String> ids = new java.util.ArrayList<>();
        List<JsonObject> quests = new java.util.ArrayList<>();
        JsonObject book = sample("quests-response.json");
        book.getAsJsonArray("chapters").forEach(chapter -> chapter.getAsJsonObject()
                .getAsJsonArray("quests").forEach(quest -> {
                    quests.add(quest.getAsJsonObject());
                    ids.add(quest.getAsJsonObject().get("id").getAsString());
                }));
        assertEquals(ids.size(), Set.copyOf(ids).size());
        for (JsonObject quest : quests) {
            List<String> needs = strings(quest, "needs");
            assertTrue(ids.containsAll(needs));
            assertTrue(needs.containsAll(strings(quest, "lines")));
        }
        JsonObject state = sample("quest-state-response.json");
        assertTrue(ids.containsAll(strings(state, "done")));
        assertTrue(ids.containsAll(strings(state, "open")));
        assertTrue(strings(state, "done").containsAll(strings(state, "unclaimed")));

        java.util.Map<String, Integer> tasks = new java.util.HashMap<>();
        sample("quest-chapter-response.json").getAsJsonArray("quests").forEach(element -> {
            JsonObject quest = element.getAsJsonObject();
            assertTrue(ids.contains(quest.get("id").getAsString()));
            tasks.put(quest.get("id").getAsString(),
                    quest.has("tasks") ? quest.getAsJsonArray("tasks").size() : 0);
        });
        state.getAsJsonArray("half").forEach(element -> {
            JsonObject half = element.getAsJsonObject();
            assertEquals(tasks.get(half.get("id").getAsString()),
                    half.getAsJsonArray("tasks").size());
        });
    }

    private static List<String> strings(JsonObject json, String name) {
        List<String> values = new java.util.ArrayList<>();
        if (json.has(name)) {
            json.getAsJsonArray(name).forEach(value -> values.add(value.getAsString()));
        }
        return values;
    }

    private static JsonObject sample(String name) throws IOException {
        return JsonParser.parseString(Files.readString(SAMPLES.resolve(name))).getAsJsonObject();
    }

    @Test
    void unknownFieldsAreIgnored() {
        Event event = Json.readEvent("{\"seq\":1,\"time\":2,\"type\":\"join\",\"later\":{\"a\":[1]}}");
        assertEquals(new Event(1, 2, EventType.JOIN, null, null, null, null, null, null), event);
    }

    @Test
    void nullOptionalFieldsCountAsMissing() {
        Event event = Json.readEvent("{\"seq\":1,\"time\":2,\"type\":\"join\",\"player\":null,\"args\":null}");
        assertNull(event.player());
        assertNull(event.args());
    }

    @Test
    void emptyArgumentsAreLeftOut() {
        Event event = new Event(1, 2, EventType.DEATH, null, null, "a", "b", List.of(), null);
        assertFalse(Json.write(event).contains("args"));
    }

    @Test
    void lineBreaksInTextStayOnOneLine() {
        Event event = new Event(1, 2, EventType.CHAT, null, null, "a\nb\r\u2028c\u0085d", null, null, "game");
        String written = Json.write(event);
        assertEquals(1, written.lines().count());
        assertFalse(written.contains("\u2028") || written.contains("\u0085"));
        assertEquals(event, Json.readEvent(written));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "",
        "{\"seq\":4,\"ty",
        "[]",
        "null",
        "{}",
        "{\"seq\":1,\"time\":2,\"type\":\"dance\"}",
        "{\"seq\":1.5,\"time\":2,\"type\":\"join\"}",
        "{\"seq\":[1],\"time\":2,\"type\":\"join\"}",
        "{\"seq\":99999999999999999999,\"time\":2,\"type\":\"join\"}",
        "{\"seq\":\"x\",\"time\":2,\"type\":\"join\"}",
        "{\"seq\":1,\"time\":2,\"type\":\"join\",\"player\":{\"uuid\":\"nope\",\"name\":\"A\"}}",
        "{\"seq\":1,\"time\":2,\"type\":\"join\",\"player\":\"A\"}",
        "{\"seq\":1,\"time\":2,\"type\":\"death\",\"args\":\"A\"}",
        "{\"seq\":1,\"time\":2,\"type\":\"chat\",\"text\":{}}",
    })
    void brokenEventsAlwaysThrowTheSameException(String json) {
        assertThrows(JsonParseException.class, () -> Json.readEvent(json));
    }
}
