package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import waypost.common.PlayerRef;

class MsgRouterTest {
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    private static final PlayerRef KIM = new PlayerRef(UUID.randomUUID(), "Kim");

    private final List<String> recorded = new ArrayList<>();
    private final List<String> looked = new ArrayList<>();
    private final MsgRouter router = new MsgRouter(
            name -> {
                looked.add(name);
                return name.equalsIgnoreCase("sam") ? Optional.of(SAM) : Optional.empty();
            },
            (from, to, text, source) ->
                    recorded.add(from.name() + ">" + to.name() + " " + text + " " + source));

    @Test
    void recordsEveryReceiverButNotTheSenderThemself() {
        router.online(ALEX, List.of(ALEX, SAM, KIM), "hi");

        assertEquals(List.of("Alex>Sam hi game", "Alex>Kim hi game"), recorded);
    }

    @Test
    void takesAMessageToAPairedPlayerWhoIsOffline() {
        assertEquals(Optional.of(SAM), router.offline(ALEX, "sam", "hi"));
        assertEquals(List.of("Alex>Sam hi game"), recorded);
    }

    /** The game reads the receivers a second time, and most selectors may then pick anew. */
    @Test
    void onlyANameAUuidOrPlainAtAllIsSureToNameTheSameReceiversAgain() {
        for (String same : new String[] {"Sam", SAM.uuid().toString(), "@a"}) {
            assertTrue(MsgRouter.namesTheSameAgain(same), same);
        }
        for (String other : new String[] {"@r", "@p", "@s", "@e[type=player]", "@a[limit=1]",
                "@a[predicate=wp:coin]", "@a[]", "@modded"}) {
            assertFalse(MsgRouter.namesTheSameAgain(other), other);
        }
    }

    @Test
    void leavesEverythingElseToTheGame() {
        assertEquals(Optional.empty(), router.offline(ALEX, "Nobody", "hi"));
        assertEquals(Optional.empty(), router.offline(ALEX, "@a", "hi"));
        assertEquals(Optional.empty(), router.offline(ALEX, "Sam", "  "));
        assertEquals(Optional.empty(), router.offline(SAM, "Sam", "hi"));
        router.online(ALEX, List.of(SAM), " ");

        assertEquals(List.of(), recorded);
        assertEquals(List.of("Nobody", "Sam"), looked, "selectors and blank messages are not looked up");
    }
}
