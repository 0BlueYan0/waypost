package waypost.common.auth;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.PlayerRef;

class DeviceStoreTest {
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");

    @TempDir
    Path dir;

    private final RateLimiterTest.TestClock clock = new RateLimiterTest.TestClock();
    private Path file;
    private DeviceStore store;
    private PairingService pairing;

    @BeforeEach
    void open() throws IOException {
        file = dir.resolve("data").resolve("devices.json");
        reopen();
    }

    private void reopen() throws IOException {
        store = DeviceStore.open(file);
        pairing = new PairingService(store, clock, new SecureRandom());
    }

    private DeviceStore.Issued pair(PlayerRef player, String deviceName) {
        return pairing.claim(pairing.create(player).code(), deviceName).orElseThrow();
    }

    /** Makes every following write fail: the temporary file cannot be opened over a folder. */
    private void blockWrites() throws IOException {
        Files.createDirectories(file.resolveSibling("devices.json.tmp").resolve("x"));
    }

    private void unblockWrites() throws IOException {
        Path blocker = file.resolveSibling("devices.json.tmp");
        Files.delete(blocker.resolve("x"));
        Files.delete(blocker);
    }

    private interface ThrowingRunnable {
        void run() throws Exception;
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

    @Test
    void tokenIs32BytesAndOnlyItsHashIsStored() throws IOException {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        assertEquals(32, Base64.getUrlDecoder().decode(issued.token()).length);
        assertFalse(issued.token().contains("="));
        String saved = Files.readString(file);
        assertFalse(saved.contains(issued.token()));
        assertTrue(saved.contains(issued.device().tokenHash()));
        assertEquals(64, issued.device().tokenHash().length());
    }

    @Test
    void revokingIsToldOnceEvenIfItCannotBeSaved() throws IOException {
        DeviceStore.Issued phone = pair(ALEX, "Phone");
        DeviceStore.Issued tablet = pair(ALEX, "Tablet");
        java.util.List<String> told = new java.util.ArrayList<>();
        store.onRevoke(device -> told.add(device.id()));
        store.revoke(ALEX.uuid(), "nothing");
        store.revoke(SAM.uuid(), phone.device().id());
        store.revoke(ALEX.uuid(), phone.device().id());
        blockWrites();
        org.junit.jupiter.api.Assertions.assertThrows(java.io.UncheckedIOException.class,
                () -> store.revoke(ALEX.uuid(), tablet.device().id()));
        assertEquals(java.util.List.of(phone.device().id(), tablet.device().id()), told);
    }

    @Test
    void tokenWorksAfterReopeningAndNotAfterRevoking() throws IOException {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        reopen();
        assertEquals(Optional.of(issued.device()), store.authenticate(issued.token()));
        assertTrue(store.revoke(ALEX.uuid(), issued.device().id()));
        assertEquals(Optional.empty(), store.authenticate(issued.token()));
        reopen();
        assertEquals(Optional.empty(), store.authenticate(issued.token()));
    }

    @Test
    void wrongOrMissingTokensAreRejected() {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        assertEquals(Optional.empty(), store.authenticate(null));
        assertEquals(Optional.empty(), store.authenticate(""));
        assertEquals(Optional.empty(), store.authenticate(issued.token() + "x"));
        assertEquals(Optional.empty(), store.authenticate(issued.device().tokenHash()));
    }

    @Test
    void listsOnlyTheDevicesOfThatPlayer() {
        DeviceStore.Issued phone = pair(ALEX, "Phone");
        DeviceStore.Issued tablet = pair(ALEX, "Tablet");
        pair(SAM, "Phone");
        assertEquals(List.of(phone.device(), tablet.device()), store.list(ALEX.uuid()));
        assertNotEquals(phone.device().id(), tablet.device().id());
    }

    @Test
    void cannotRevokeSomeoneElsesDevice() {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        assertFalse(store.revoke(SAM.uuid(), issued.device().id()));
        assertFalse(store.revoke(ALEX.uuid(), "nothing"));
        assertTrue(store.authenticate(issued.token()).isPresent());
    }

    @Test
    void revokingTheLastDeviceUnpairsThePlayer() throws IOException {
        DeviceStore.Issued phone = pair(ALEX, "Phone");
        DeviceStore.Issued tablet = pair(ALEX, "Tablet");
        store.revoke(ALEX.uuid(), phone.device().id());
        assertTrue(store.isPaired(ALEX.uuid()));
        store.revoke(ALEX.uuid(), tablet.device().id());
        assertFalse(store.isPaired(ALEX.uuid()));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        reopen();
        assertFalse(store.isPaired(ALEX.uuid()));
    }

    @Test
    void renameKeepsTheTokenAndMovesTheName() throws IOException {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
        store.rename(renamed);
        assertTrue(store.authenticate(issued.token()).isPresent());
        assertEquals(Optional.of(renamed), store.findPaired("rOBIN"));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(renamed), store.findPaired("Robin"));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertEquals(Optional.empty(), store.findPaired(null));
    }

    @Test
    void theNameUpdatedLastWinsWhenTwoPlayersShareIt() throws IOException {
        pair(ALEX, "Phone");
        pair(SAM, "Phone");
        PlayerRef samAsAlex = new PlayerRef(SAM.uuid(), "alex");
        store.rename(samAsAlex);
        assertEquals(Optional.of(samAsAlex), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(samAsAlex), store.findPaired("Alex"));
        // Logging in again under an unchanged name is also an update of that name.
        store.rename(ALEX);
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void aNameTakenByAPlayerWithoutDevicesNoLongerLeadsToTheOldOwner() throws IOException {
        pair(ALEX, "Phone");
        store.rename(new PlayerRef(SAM.uuid(), "alex"));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertEquals(Optional.of(ALEX), store.player(ALEX.uuid()));
        assertTrue(store.isPaired(ALEX.uuid()));
        assertFalse(store.isPaired(SAM.uuid()));
        assertFalse(Files.readString(file).contains(SAM.uuid().toString()));
        reopen();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertEquals(Optional.of(ALEX), store.player(ALEX.uuid()));
        // Seen with the name again, so it is theirs again.
        store.rename(ALEX);
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void revokingTheNewOwnerOfANameDoesNotBringTheOldOneBack() throws IOException {
        pair(ALEX, "Phone");
        DeviceStore.Issued sam = pair(new PlayerRef(SAM.uuid(), "Alex"), "Phone");
        store.revoke(SAM.uuid(), sam.device().id());
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        pair(ALEX, "Tablet");
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void askingToPairAlsoTakesANameOver() throws IOException {
        pair(ALEX, "Phone");
        pairing.create(new PlayerRef(SAM.uuid(), "Alex"));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        pairing.create(ALEX);
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void pairingUpdatesTheNameToo() throws IOException {
        pair(ALEX, "Phone");
        PlayerRef samAsAlex = new PlayerRef(SAM.uuid(), "Alex");
        pair(samAsAlex, "Phone");
        assertEquals(Optional.of(samAsAlex), store.findPaired("Alex"));
        pair(ALEX, "Tablet");
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    /** Alex asks to pair, and before the code is used the name is seen on Sam. */
    private DeviceStore.Issued pairAlexAfterSamTookTheName() {
        PairingService.Offer offer = pairing.create(ALEX);
        store.rename(new PlayerRef(SAM.uuid(), "alex"));
        return pairing.claim(offer.code(), "Phone").orElseThrow();
    }

    @Test
    void aNameTakenWhilePairingStaysOutdatedUntilTheOwnerIsSeenAgain() throws IOException {
        DeviceStore.Issued issued = pairAlexAfterSamTookTheName();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertEquals(Optional.of(issued.device()), store.authenticate(issued.token()));
        reopen();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertTrue(store.authenticate(issued.token()).isPresent());
        store.rename(ALEX);
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void usingTheCodeDoesNotTakeTheNameBackFromAPairedPlayer() throws IOException {
        pair(SAM, "Phone");
        pairAlexAfterSamTookTheName();
        PlayerRef samAsAlex = new PlayerRef(SAM.uuid(), "alex");
        assertEquals(Optional.of(samAsAlex), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(samAsAlex), store.findPaired("Alex"));
    }

    @Test
    void anotherDeviceDoesNotRefreshATakenName() throws IOException {
        pair(ALEX, "Tablet");
        pairAlexAfterSamTookTheName();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.empty(), store.findPaired("Alex"));
    }

    @Test
    void seeingTheOwnerAgainBeforeTheCodeIsUsedRestoresTheName() throws IOException {
        PairingService.Offer offer = pairing.create(ALEX);
        store.rename(new PlayerRef(SAM.uuid(), "alex"));
        store.rename(ALEX);
        pairing.claim(offer.code(), "Phone").orElseThrow();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void askingAgainRestoresATakenName() throws IOException {
        pairing.create(ALEX);
        store.rename(new PlayerRef(SAM.uuid(), "alex"));
        pair(ALEX, "Phone");
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
        reopen();
        assertEquals(Optional.of(ALEX), store.findPaired("Alex"));
    }

    @Test
    void looksUpTheCurrentNameOfAPairedPlayer() throws IOException {
        assertEquals(Optional.empty(), store.player(ALEX.uuid()));
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        assertEquals(Optional.of(ALEX), store.player(ALEX.uuid()));
        PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
        store.rename(renamed);
        assertEquals(Optional.of(renamed), store.player(ALEX.uuid()));
        reopen();
        assertEquals(Optional.of(renamed), store.player(ALEX.uuid()));
        store.revoke(ALEX.uuid(), issued.device().id());
        assertEquals(Optional.empty(), store.player(ALEX.uuid()));
    }

    @Test
    void renamingAPlayerWithoutDevicesStoresNothing() {
        store.rename(ALEX);
        assertFalse(store.isPaired(ALEX.uuid()));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
        assertFalse(Files.exists(file));
    }

    @Test
    void failedWriteAddsNothing() throws IOException {
        blockWrites();
        PairingService.Offer offer = pairing.create(ALEX);
        assertThrows(UncheckedIOException.class, () -> pairing.claim(offer.code(), "Phone"));
        assertFalse(store.isPaired(ALEX.uuid()));
        assertEquals(List.of(), store.list(ALEX.uuid()));
        unblockWrites();
        // The code was not used up, so the player does not have to start again.
        assertTrue(pairing.claim(offer.code(), "Phone").isPresent());
    }

    @Test
    void failedWriteStillRevokesButReportsIt() throws IOException {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        blockWrites();
        assertThrows(UncheckedIOException.class,
                () -> store.revoke(ALEX.uuid(), issued.device().id()));
        assertEquals(Optional.empty(), store.authenticate(issued.token()));
        assertFalse(store.isPaired(ALEX.uuid()));
        reopen();
        assertTrue(store.authenticate(issued.token()).isPresent());
    }

    @Test
    void failedWriteDoesNotStopARename() throws Exception {
        pair(ALEX, "Phone");
        blockWrites();
        PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
        String log = logOf(() -> assertDoesNotThrow(() -> store.rename(renamed)));
        assertTrue(log.contains("devices.json"), log);
        assertEquals(Optional.of(renamed), store.findPaired("Robin"));
    }

    @Test
    void brokenFileIsKeptUnderAnotherNameWithoutLoggingItsContent() throws Exception {
        Files.createDirectories(file.getParent());
        List<String> broken = List.of("{\"devices\":[{\"tokenHash\":\"secret-one", "",
                "{\"devices\":[{\"id\":\"secret-two\"}],\"players\":[]}");
        for (String content : broken) {
            Files.writeString(file, content);
            String log = logOf(this::reopen);
            assertTrue(log.contains("devices.json"), log);
            assertFalse(log.contains("secret"), log);
            assertFalse(store.isPaired(ALEX.uuid()));
            assertFalse(Files.exists(file));
        }
        try (Stream<Path> files = Files.list(file.getParent())) {
            List<String> kept = files.map(path -> {
                try {
                    return Files.readString(path);
                } catch (IOException e) {
                    throw new UncheckedIOException(e);
                }
            }).sorted().toList();
            assertEquals(broken.stream().sorted().toList(), kept);
        }
        pair(ALEX, "Phone");
        assertTrue(Files.exists(file));
    }

    @Test
    void unreadableFileIsNotTreatedAsEmpty() throws IOException {
        Files.createDirectories(file.resolve("x"));
        assertThrows(IOException.class, () -> DeviceStore.open(file));
        assertTrue(Files.isDirectory(file.resolve("x")));
    }

    @Test
    void leftoverTemporaryFileIsIgnored() throws IOException {
        pair(ALEX, "Phone");
        byte[] saved = Files.readAllBytes(file);
        Files.writeString(file.resolveSibling("devices.json.tmp"), "{\"dev");
        reopen();
        assertTrue(store.isPaired(ALEX.uuid()));
        assertArrayEquals(saved, Files.readAllBytes(file));
    }

    @Test
    void toStringHidesTokenAndHash() {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        for (String text : List.of(issued.toString(), issued.device().toString())) {
            assertFalse(text.contains(issued.token()), text);
            assertFalse(text.contains(issued.device().tokenHash()), text);
        }
    }

    @Test
    void readsDoNotWaitForAWriter() throws Exception {
        DeviceStore.Issued issued = pair(ALEX, "Phone");
        // Writers hold the monitor of the store while they are on the disk.
        synchronized (store) {
            CompletableFuture.runAsync(() -> {
                store.authenticate(issued.token());
                store.isPaired(ALEX.uuid());
                store.findPaired("Alex");
                store.player(ALEX.uuid());
                store.list(ALEX.uuid());
            }).get(Duration.ofSeconds(5).toMillis(), TimeUnit.MILLISECONDS);
        }
    }
}
