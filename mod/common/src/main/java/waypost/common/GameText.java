package waypost.common;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.Reader;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Traditional Chinese for common deaths and advancements, from
 * {@code protocol/game-text.zh-Hant.json}. The rules are those of the apps, so that a notification
 * says what the timeline says.
 */
public final class GameText {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final String TABLES = "/waypost/game-text.zh-Hant.json";
    private static final Pattern ARGUMENT = Pattern.compile("%([1-9])\\$s");

    private final JsonObject deaths;
    private final JsonObject mobs;
    private final JsonObject advancements;

    private GameText(JsonObject tables) {
        this.deaths = table(tables, "deaths");
        this.mobs = table(tables, "mobs");
        this.advancements = table(tables, "advancements");
    }

    /** Without the tables everything stays in the English of the game. */
    public static GameText load() {
        try (InputStream in = GameText.class.getResourceAsStream(TABLES)) {
            if (in != null) {
                Reader reader = new InputStreamReader(in, StandardCharsets.UTF_8);
                return new GameText(JsonParser.parseReader(reader).getAsJsonObject());
            }
            LOG.warn("The translations are missing from the mod");
        } catch (IOException | RuntimeException e) {
            LOG.warn("Cannot read the translations", e);
        }
        return new GameText(new JsonObject());
    }

    private static JsonObject table(JsonObject tables, String name) {
        return tables.has(name) ? tables.getAsJsonObject(name) : new JsonObject();
    }

    private static String find(JsonObject table, String key) {
        return key != null && table.has(key) ? table.get(key).getAsString() : null;
    }

    /**
     * @param english  what the game said, kept if this cannot be translated
     * @param isPlayer an argument that is the name of a player is never translated as a mob
     */
    public String death(String key, List<String> args, String english, Predicate<String> isPlayer) {
        String template = find(deaths, key);
        if (template == null) {
            return english;
        }
        List<String> given = args == null ? List.of() : args;
        Matcher found = ARGUMENT.matcher(template);
        StringBuilder result = new StringBuilder();
        int rest = 0;
        boolean skipSpace = false;
        // One pass over the template, so a % inside an argument is only text.
        while (found.find()) {
            int index = found.group(1).charAt(0) - '1';
            if (index >= given.size()) {
                return english;
            }
            String argument = given.get(index);
            // The first one is who died.
            if (index > 0 && !isPlayer.test(argument)) {
                String mob = find(mobs, argument);
                argument = mob != null ? mob : argument;
            }
            // Chinese is written without spaces, unlike the names the templates make room for.
            String head = template.substring(skipSpace ? rest + 1 : rest, found.start());
            if (head.endsWith(" ") && !argument.isEmpty()
                    && Character.isIdeographic(argument.codePointAt(0))) {
                head = head.substring(0, head.length() - 1);
            }
            result.append(head).append(argument);
            rest = found.end();
            skipSpace = rest < template.length() && template.charAt(rest) == ' '
                    && !argument.isEmpty()
                    && Character.isIdeographic(argument.codePointBefore(argument.length()));
        }
        return result.append(template.substring(skipSpace ? rest + 1 : rest)).toString();
    }

    public String advancement(String key, String english) {
        String translated = find(advancements, key);
        return translated != null ? translated : english;
    }
}
