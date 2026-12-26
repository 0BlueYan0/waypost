package waypost.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;

class PushRulesTest {
    @TempDir
    Path dir;

    private Phones phones;
    private String alex;
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    private static final PlayerRef KIM = new PlayerRef(UUID.randomUUID(), "Kim");
    private static final UUID SERVER = UUID.fromString("00000000-0000-0000-0000-00000000000a");

    @BeforeEach
    void start() throws IOException {
        phones = new Phones(dir);
        alex = phones.pair(SAM);
    }

    private static Event event(EventType type, PlayerRef who, PlayerRef to, String text) {
        return new Event(1, 1, type, who, to, text, null, null, null);
    }

    private PushRules rules() {
        return new PushRules(phones.store, phones.devices, phones.game, SERVER, phones.clock);
    }

    private void only(String kind, List<PlayerRef> followed) {
        phones.settings(alex, new PushStore.Settings(alex, SAM.uuid(),
                "https://bark.example/key001", "zh-Hant", kind.equals("msg"),
                kind.equals("mention"), kind.equals("follow"), kind.equals("death"),
                kind.equals("advancement"), kind.equals("quest"), followed, false));
    }

    private static List<Event> oneOfEach() {
        return List.of(
                event(EventType.MSG, ALEX, SAM, "psst"),
                event(EventType.CHAT, ALEX, null, "hi sam"),
                event(EventType.JOIN, ALEX, null, null),
                event(EventType.DEATH, ALEX, null, "Alex died"),
                event(EventType.ADVANCEMENT, ALEX, null, "Stone Age"),
                event(EventType.QUEST, ALEX, null, "First Machine"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"msg", "mention", "follow", "death", "advancement", "quest", "none"})
    void eachSwitchSendsItsOwnKindOnly(String kind) {
        only(kind, List.of(ALEX));
        List<Event> events = oneOfEach();
        List<String> kinds = List.of("msg", "mention", "follow", "death", "advancement", "quest");
        for (int i = 0; i < events.size(); i++) {
            assertEquals(kind.equals(kinds.get(i)) ? 1 : 0, rules().apply(events.get(i)).size(),
                    events.get(i).type().wireName());
        }
    }

    private PushStore.Settings everything(String device, PlayerRef owner, String key) {
        return new PushStore.Settings(device, owner.uuid(), "https://bark.example/" + key,
                "zh-Hant", true, true, true, true, true, true, List.of(ALEX), false);
    }

    @Test
    void theTextsFollowTheDesign() {
        phones.settings(alex, everything(alex, SAM, "key001"));
        PushRules rules = rules();
        List<PushRules.Notification> all = oneOfEach().stream()
                .map(event -> rules.apply(event).get(0).notification())
                .toList();
        String chat = "waypost://chat?s=" + SERVER + "&p=" + ALEX.uuid();
        String feed = "waypost://feed?s=" + SERVER;
        assertEquals(new PushRules.Notification("Alex", "psst", ALEX.uuid(), chat, true), all.get(0));
        assertEquals(new PushRules.Notification("Alex", "hi sam", ALEX.uuid(), feed, false), all.get(1));
        assertEquals(new PushRules.Notification("Alex", "上線了", ALEX.uuid(), feed, false), all.get(2));
        assertEquals("Alex", all.get(3).title());
        assertEquals("died", all.get(3).body());
        assertEquals("達成成就：Stone Age", all.get(4).body());
        assertEquals("完成任務：First Machine", all.get(5).body());
    }

    @Test
    void englishPhonesGetEnglish() {
        phones.settings(alex, new PushStore.Settings(alex, SAM.uuid(),
                "https://bark.example/key001", "en", true, true, true, true, true, true,
                List.of(ALEX), false));
        PushRules rules = rules();
        assertEquals("joined",
                rules.apply(event(EventType.JOIN, ALEX, null, null)).get(0).notification().body());
        Event death = new Event(1, 1, EventType.DEATH, ALEX, null, "Alex was pricked to death",
                "death.attack.cactus", List.of("Alex"), null);
        assertEquals("was pricked to death",
                rules.apply(death).get(0).notification().body());
        Event advancement = new Event(1, 1, EventType.ADVANCEMENT, ALEX, null, "Stone Age",
                "advancements.story.mine_stone.title", null, null);
        assertEquals("earned Stone Age",
                rules.apply(advancement).get(0).notification().body());
        assertEquals("finished First Machine", rules.apply(
                event(EventType.QUEST, ALEX, null, "First Machine")).get(0).notification().body());
    }

    private String deathOf(PlayerRef who, String language, String key, List<String> args,
            String english) {
        phones.settings(alex, new PushStore.Settings(alex, SAM.uuid(),
                "https://bark.example/key001", language, false, false, false, true, false, false,
                List.of(), false));
        return rules().apply(new Event(1, 1, EventType.DEATH, who, null, english, key, args, null))
                .get(0).notification().body();
    }

    /** The title is the name already. */
    @Test
    void noTranslatedDeathStartsWithTheName() throws IOException {
        JsonObject deaths;
        try (InputStream in = getClass().getResourceAsStream("/waypost/game-text.zh-Hant.json")) {
            deaths = JsonParser.parseReader(new InputStreamReader(in, StandardCharsets.UTF_8))
                    .getAsJsonObject().getAsJsonObject("deaths");
        }
        assertTrue(deaths.size() > 60, "deaths " + deaths.size());
        for (String key : deaths.keySet()) {
            String whole = deaths.get(key).getAsString()
                    .replace("%1$s", "Alex").replace("%2$s", "Kim").replace("%3$s", "Bow");
            assertTrue(whole.startsWith("Alex "), key);
            assertEquals(whole.substring("Alex ".length()), deathOf(ALEX, "zh-Hant", key,
                    List.of("Alex", "Kim", "Bow"), "Alex died"), key);
        }
    }

    @ParameterizedTest
    @CsvSource(delimiter = '|', value = {
        "Alex was slain by Alex | was slain by Alex",
        "Alex  fell | fell",
        // Not of the form "name, then what happened": kept as it is.
        "Alexander died | Alexander died",
        "Alex's soul was reaped | Alex's soul was reaped",
        "Alex, the brave, died | Alex, the brave, died",
        "[Red] Alex died | [Red] Alex died",
        "RIP Alex | RIP Alex",
        "alex died | alex died",
        "Alex | Alex",
        "'Alex ' | 'Alex '",
    })
    void onlyTheNameInFrontIsLeftOut(String said, String body) {
        for (String language : List.of("en", "zh-Hant")) {
            assertEquals(body, deathOf(ALEX, language, "death.unheard", List.of("Alex"), said));
        }
    }

    /** Between two Chinese words there is no space, as in the timeline. */
    @Test
    void aChineseNameInFrontIsLeftOutToo() {
        PlayerRef ming = new PlayerRef(UUID.randomUUID(), "小明");
        assertEquals("溺死了", deathOf(ming, "zh-Hant", "death.attack.drown",
                List.of("小明"), "小明 drowned"));
        assertEquals("drowned", deathOf(ming, "en", "death.attack.drown",
                List.of("小明"), "小明 drowned"));
    }

    @Test
    void aPrivateMessageReachesItsReceiverOnly() {
        String kim = phones.pair(KIM);
        String other = phones.pair(ALEX);
        phones.settings(alex, everything(alex, SAM, "key001"));
        phones.settings(kim, everything(kim, KIM, "key002"));
        phones.settings(other, everything(other, ALEX, "key003"));
        assertEquals(List.of(alex), rules().apply(event(EventType.MSG, ALEX, SAM, "psst"))
                .stream().map(PushRules.Delivery::device).toList());
    }

    @Test
    void nothingAboutYourselfIsSent() {
        phones.settings(alex, everything(alex, SAM, "key001"));
        for (EventType type : List.of(
                EventType.CHAT, EventType.DEATH, EventType.ADVANCEMENT, EventType.JOIN)) {
            assertTrue(rules().apply(event(type, SAM, null, "Sam")).isEmpty(), type.wireName());
        }
    }

    @ParameterizedTest
    @ValueSource(strings = {"Samuel", "sam_2", "2Sam", "_sam", "S am", "Sa"})
    void aNameInsideAnotherIsNoMention(String text) {
        only("mention", List.of());
        assertTrue(rules().apply(event(EventType.CHAT, ALEX, null, text)).isEmpty());
    }

    @ParameterizedTest
    @ValueSource(strings = {"SAM!", "Sam你好", "你好sam", "hi, sam.", "@Sam", "Samuel and Sam"})
    void theWholeNameIsAMention(String text) {
        only("mention", List.of());
        assertEquals(1, rules().apply(event(EventType.CHAT, ALEX, null, text)).size());
    }

    @Test
    void nothingIsSentWhileInTheGameOrBanned() {
        phones.settings(alex, everything(alex, SAM, "key001"));
        phones.game.online.add(SAM);
        oneOfEach().forEach(event -> assertTrue(rules().apply(event).isEmpty()));
        phones.game.online.clear();
        phones.game.banned.add(SAM.uuid());
        oneOfEach().forEach(event -> assertTrue(rules().apply(event).isEmpty()));
    }

    @Test
    void aRevokedDeviceOrABrokenKeyGetsNothing() {
        phones.settings(alex, everything(alex, SAM, "key001").failed(true));
        oneOfEach().forEach(event -> assertTrue(rules().apply(event).isEmpty()));
        phones.settings(alex, everything(alex, SAM, "key001"));
        phones.devices.revoke(SAM.uuid(), alex);
        oneOfEach().forEach(event -> assertTrue(rules().apply(event).isEmpty()));
    }

    @Test
    void theSameJoinIsToldOnceInFiveMinutes() {
        phones.settings(alex, new PushStore.Settings(alex, SAM.uuid(),
                "https://bark.example/key001", "en", false, false, true, false, false, false,
                List.of(ALEX, KIM), false));
        PushRules rules = rules();
        Event alexJoins = event(EventType.JOIN, ALEX, null, null);
        assertEquals(1, rules.apply(alexJoins).size());
        assertEquals(0, rules.apply(alexJoins).size());
        assertEquals(1, rules.apply(event(EventType.JOIN, KIM, null, null)).size());
        phones.clock.advance(Duration.ofMinutes(4).plusSeconds(59));
        assertEquals(0, rules.apply(alexJoins).size());
        phones.clock.advance(Duration.ofSeconds(1));
        assertEquals(1, rules.apply(alexJoins).size());
    }
}
