package waypost.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.PlayerRef;

class PushStoreTest {
    @TempDir
    Path dir;

    private static final UUID ALEX = UUID.randomUUID();

    private static PushStore.Settings settings(String device, UUID player, String url) {
        return new PushStore.Settings(device, player, url, "en", true, false, true, false, true,
                true, List.of(new PlayerRef(UUID.randomUUID(), "Sam")), false);
    }

    @Test
    void settingsSurviveARestart() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.Settings mine = settings("a", ALEX, "https://bark.example/key001");
        PushStore.open(file).put(mine);
        PushStore.open(file).markFailed("a", mine.url());
        assertEquals(mine.failed(true), PushStore.open(file).get("a").orElseThrow());
        assertTrue(PushStore.open(file).get("a").orElseThrow().quest());
    }

    @Test
    void aFileFromBeforeQuestsIsRead() throws IOException {
        Path file = dir.resolve("push.json");
        PushStore.open(file).put(settings("a", ALEX, "https://bark.example/key001"));
        String written = Files.readString(file);
        assertTrue(written.contains("\"quest\":true"));
        Files.writeString(file, written.replace(",\"quest\":true", ""));
        assertFalse(PushStore.open(file).get("a").orElseThrow().quest());
    }

    @Test
    void onePlayerHasAnAddressOnOneDevice() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(settings("a", ALEX, "https://bark.example/key001"));
        store.put(settings("b", UUID.randomUUID(), "https://bark.example/key001"));
        store.put(settings("c", ALEX, "https://bark.example/key001"));
        assertTrue(store.get("a").isEmpty());
        assertTrue(store.get("b").isPresent(), "another player's");
        assertTrue(store.get("c").isPresent());
    }

    @Test
    void anOldFailureDoesNotStopANewAddress() throws IOException {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        store.put(settings("a", ALEX, "https://bark.example/key002"));
        store.markFailed("a", "https://bark.example/key001");
        assertFalse(store.get("a").orElseThrow().failed());
    }

    /** A change that reads and saves must not lose a failure that is found in between. */
    @Test
    void aFailureFoundDuringAChangeIsNotForgotten() throws Exception {
        PushStore store = PushStore.open(dir.resolve("push.json"));
        String url = "https://bark.example/key001";
        store.put(settings("a", ALEX, url));
        Thread failing = new Thread(() -> store.markFailed("a", url));
        store.update("a", stored -> {
            failing.start();
            // Either it waits for this change, or it is over before the change is saved.
            while (failing.getState() != Thread.State.BLOCKED
                    && failing.getState() != Thread.State.TERMINATED) {
                Thread.onSpinWait();
            }
            return stored.orElseThrow();
        });
        failing.join(5000);
        assertTrue(store.get("a").orElseThrow().failed());
    }

    @Test
    void aBrokenFileIsSetAside() throws IOException {
        Path file = dir.resolve("push.json");
        Files.writeString(file, "{\"devices\":[{");
        assertTrue(PushStore.open(file).all().isEmpty());
        assertTrue(Files.exists(dir.resolve("push.json.broken-1")));
        assertFalse(Files.exists(file));
    }
}
