package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import org.junit.jupiter.api.Test;

class SnapshotTest {
    private final UUID banned = UUID.randomUUID();
    private final UUID expired = UUID.randomUUID();
    private final UUID listed = UUID.randomUUID();
    private final UUID op = UUID.randomUUID();
    private final UUID stranger = UUID.randomUUID();

    private Snapshot snapshot(boolean whitelist) {
        return new Snapshot("A server", List.of(),
                Map.of(banned, Long.MAX_VALUE, expired, 1000L),
                whitelist, Set.of(listed, banned), Set.of(op));
    }

    @Test
    void withoutAWhitelistOnlyBansCount() {
        Snapshot open = snapshot(false);

        assertFalse(open.isAllowed(banned, 2000));
        assertTrue(open.isAllowed(expired, 2000), "an expired ban does not count");
        assertFalse(open.isAllowed(expired, 500));
        assertTrue(open.isAllowed(stranger, 2000));
    }

    @Test
    void withAWhitelistOnlyListedPlayersAndAdminsGetIn() {
        Snapshot closed = snapshot(true);

        assertTrue(closed.isAllowed(listed, 2000));
        assertTrue(closed.isAllowed(op, 2000));
        assertFalse(closed.isAllowed(stranger, 2000));
        assertFalse(closed.isAllowed(banned, 2000), "a ban beats the whitelist");
    }

    @Test
    void theServerNameIsOneLineWithoutColours() {
        assertEquals("My Server rocks", Snapshot.cleanName("§aMy §lServer\r\nrocks§"));
        assertEquals("Minecraft", Snapshot.cleanName("§a  \n "));
        assertEquals("Minecraft", Snapshot.cleanName(null));
    }
}
