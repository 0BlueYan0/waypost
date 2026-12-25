package waypost.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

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
