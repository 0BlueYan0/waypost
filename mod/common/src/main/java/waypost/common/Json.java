package waypost.common;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParseException;
import com.google.gson.JsonParser;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/**
 * Converts events to and from the protocol format. Written by hand because the Gson in Minecraft
 * 1.18.2 (2.8.9) cannot map records.
 */
public final class Json {
    private Json() {}

    /** Returns a single line. Fields that are {@code null} are left out. */
    public static String write(Event event) {
        JsonObject json = new JsonObject();
        json.addProperty("seq", event.seq());
        json.addProperty("time", event.time());
        json.addProperty("type", event.type().wireName());
        addPlayer(json, "player", event.player());
        addPlayer(json, "to", event.to());
        addString(json, "text", event.text());
        addString(json, "key", event.key());
        if (event.args() != null) {
            JsonArray args = new JsonArray();
            event.args().forEach(args::add);
            json.add("args", args);
        }
        addString(json, "source", event.source());
        // Gson escapes every other line break. Some readers also split lines at U+0085.
        return json.toString().replace("\u0085", "\\u0085");
    }

    /** @throws JsonParseException for anything that is not a complete event of a known type */
    public static Event readEvent(String json) {
        try {
            JsonObject object = JsonParser.parseString(json).getAsJsonObject();
            return new Event(
                    readLong(object, "seq"),
                    readLong(object, "time"),
                    EventType.fromWireName(object.get("type").getAsString()),
                    readPlayer(object, "player"),
                    readPlayer(object, "to"),
                    readString(object, "text"),
                    readString(object, "key"),
                    readStrings(object, "args"),
                    readString(object, "source"));
        } catch (JsonParseException e) {
            throw e;
        } catch (RuntimeException e) {
            // Gson reports a wrong type or a missing field with several unrelated exceptions.
            throw new JsonParseException("not a valid event", e);
        }
    }

    private static void addString(JsonObject json, String name, String value) {
        if (value != null) {
            json.addProperty(name, value);
        }
    }

    private static void addPlayer(JsonObject json, String name, PlayerRef player) {
        if (player != null) {
            JsonObject value = new JsonObject();
            value.addProperty("uuid", player.uuid().toString());
            value.addProperty("name", player.name());
            json.add(name, value);
        }
    }

    /** Gson would silently turn 1.5 into 1 and wrap numbers that do not fit. */
    private static long readLong(JsonObject json, String name) {
        return Long.parseLong(json.getAsJsonPrimitive(name).getAsString());
    }

    private static JsonElement optional(JsonObject json, String name) {
        JsonElement value = json.get(name);
        return value == null || value.isJsonNull() ? null : value;
    }

    private static String readString(JsonObject json, String name) {
        JsonElement value = optional(json, name);
        return value == null ? null : value.getAsString();
    }

    private static PlayerRef readPlayer(JsonObject json, String name) {
        JsonElement value = optional(json, name);
        if (value == null) {
            return null;
        }
        JsonObject player = value.getAsJsonObject();
        return new PlayerRef(
                UUID.fromString(player.get("uuid").getAsString()), player.get("name").getAsString());
    }

    private static List<String> readStrings(JsonObject json, String name) {
        JsonElement value = optional(json, name);
        if (value == null) {
            return null;
        }
        List<String> strings = new ArrayList<>();
        value.getAsJsonArray().forEach(element -> strings.add(element.getAsString()));
        return strings;
    }
}
