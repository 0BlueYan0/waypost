package waypost.common.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Duration;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class SkinsTest {
    private static final String HASH_1 =
            "708e555f8473e9b2295e2203dcdad55d9f0e74154cb02581544d20dd8ed84383";
    private static final String HASH_2 =
            "e2eb782bd5772145f63a01214a81acce6b5771c119d457c7980590dc4ca642a6";
    private static final String HOST = "http://textures.minecraft.net/texture/";

    @TempDir
    Path dir;

    /** A {@code textures} value as Mojang's session server sends it for a public account. */
    private static String real(int number) throws IOException {
        try (InputStream in = SkinsTest.class.getResourceAsStream("/textures-" + number + ".txt")) {
            return new String(in.readAllBytes(), StandardCharsets.US_ASCII).trim();
        }
    }

    private static String encoded(String json) {
        return Base64.getEncoder().encodeToString(json.getBytes(StandardCharsets.UTF_8));
    }

    private static String skinAt(String url) {
        return encoded("{\"textures\":{\"SKIN\":{\"url\":\"" + url + "\"}}}");
    }

    private Path file() {
        return dir.resolve("skins.json");
    }

    /** Closing waits for what is still being worked on. */
    private Skins.Listing seeAndClose(Map<UUID, String> textures) {
        Skins skins = Skins.open(file());
        skins.see(textures);
        skins.close();
        return skins.listing();
    }

    private static Map<String, String> entries(Skins.Listing listing) {
        Map<String, String> entries = new LinkedHashMap<>();
        JsonParser.parseString(listing.json()).getAsJsonObject().getAsJsonObject("skins")
                .entrySet().forEach(e -> entries.put(e.getKey(), e.getValue().getAsString()));
        return entries;
    }

    @Test
    void realTexturesGiveTheHashOfTheSkin() throws IOException {
        assertEquals(Optional.of(HASH_1), Skins.hash(real(1)));
        assertEquals(Optional.of(HASH_2), Skins.hash(real(2)));
    }

    @Test
    void acceptsHttpsAnyCaseOfTheHostAndShortHashes() {
        assertEquals(Optional.of(HASH_1),
                Skins.hash(skinAt("https://Textures.Minecraft.NET/texture/" + HASH_1)));
        assertEquals(Optional.of(HASH_1.substring(0, 56)),
                Skins.hash(skinAt(HOST + HASH_1.substring(0, 56))));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "http://example.com/texture/" + HASH_1,
        "http://textures.minecraft.net.example.com/texture/" + HASH_1,
        "http://user@textures.minecraft.net/texture/" + HASH_1,
        "http://textures.minecraft.net:80/texture/" + HASH_1,
        "ftp://textures.minecraft.net/texture/" + HASH_1,
        "//textures.minecraft.net/texture/" + HASH_1,
        HOST + HASH_1 + "?a=b",
        HOST + HASH_1 + "#a",
        HOST + HASH_1 + "/",
        HOST + "x/" + HASH_1,
        HOST + "../" + HASH_1,
        HOST + "%2e%2e/" + HASH_1,
        HOST + "708E555F8473E9B2295E2203DCDAD55D9F0E74154CB02581544D20DD8ED84383",
        HOST + "708e555f8473e9b2295e2203dcdad55d9f0e74154cb02581544d20d",
        HOST + HASH_1 + "0",
        HOST,
        "not a url",
    })
    void otherAddressesAreSkipped(String url) {
        assertEquals(Optional.empty(), Skins.hash(skinAt(url)));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "",
        "not base64 !",
        "e30",
        "{}",
    })
    void brokenValuesAreSkipped(String value) {
        assertEquals(Optional.empty(), Skins.hash(value));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "not json",
        "{\"textures\":",
        "[]",
        "{}",
        "{\"textures\":[]}",
        "{\"textures\":{\"CAPE\":{\"url\":\"" + HOST + HASH_1 + "\"}}}",
        "{\"textures\":{\"SKIN\":{}}}",
        "{\"textures\":{\"SKIN\":{\"url\":{}}}}",
    })
    void brokenContentIsSkipped(String json) {
        assertEquals(Optional.empty(), Skins.hash(encoded(json)));
    }

    @Test
    void deeplyNestedContentIsSkipped() {
        assertEquals(Optional.empty(), Skins.hash(encoded("[".repeat(100_000))));
    }

    @Test
    void keepsSkinsOverARestartWithTheSameTag() throws IOException {
        UUID alex = UUID.randomUUID();
        UUID sam = UUID.randomUUID();
        Skins.Listing before = seeAndClose(Map.of(alex, real(1), sam, real(2)));
        assertEquals(Map.of(alex.toString(), HASH_1, sam.toString(), HASH_2), entries(before));

        Skins reopened = Skins.open(file());
        assertEquals(before, reopened.listing());
        reopened.close();
    }

    @Test
    void theTagFollowsTheContent() throws IOException {
        UUID alex = UUID.randomUUID();
        Skins.Listing empty = seeAndClose(Map.of());
        Skins.Listing first = seeAndClose(Map.of(alex, real(1)));
        Skins.Listing changed = seeAndClose(Map.of(alex, real(2)));
        assertNotEquals(empty.etag(), first.etag());
        assertNotEquals(first.etag(), changed.etag());
        assertEquals(Map.of(alex.toString(), HASH_2), entries(changed));
        assertEquals(first, seeAndClose(Map.of(alex, real(1))));
    }

    @Test
    void writesOnlyWhenASkinChanges() throws IOException {
        UUID alex = UUID.randomUUID();
        UUID sam = UUID.randomUUID();
        seeAndClose(Map.of(alex, real(1), sam, real(2)));
        FileTime old = FileTime.fromMillis(1000);
        Files.setLastModifiedTime(file(), old);

        // The same skin in another value, as every login gives a new one, and another order.
        seeAndClose(Map.of(alex, skinAt(HOST + HASH_1)));
        seeAndClose(Map.of(sam, real(2)));
        assertEquals(old, Files.getLastModifiedTime(file()));

        seeAndClose(Map.of(alex, real(2)));
        assertNotEquals(old, Files.getLastModifiedTime(file()));
    }

    @Test
    void aValueWithoutASkinKeepsTheRememberedOne() throws IOException {
        UUID alex = UUID.randomUUID();
        Skins.Listing before = seeAndClose(Map.of(alex, real(1)));
        assertEquals(before, seeAndClose(Map.of(alex, encoded("{\"textures\":{}}"))));
    }

    @Test
    void theFiveHundredAndFirstPushesOutTheOneNotSeenLongest() throws IOException {
        String value = real(1);
        UUID[] players = new UUID[501];
        Skins skins = Skins.open(file());
        for (int i = 0; i < 500; i++) {
            players[i] = UUID.randomUUID();
            skins.see(Map.of(players[i], value));
        }
        // Seen again, so the second is now the one not seen longest.
        skins.see(Map.of(players[0], value));
        players[500] = UUID.randomUUID();
        skins.see(Map.of(players[500], value));
        skins.close();

        Map<String, String> entries = entries(skins.listing());
        assertEquals(500, entries.size());
        assertTrue(entries.containsKey(players[0].toString()));
        assertTrue(!entries.containsKey(players[1].toString()));
        assertTrue(entries.containsKey(players[500].toString()));
    }

    private final AtomicInteger parsed = new AtomicInteger();

    private Skins counting(Duration retry) {
        return Skins.open(file(), retry, value -> {
            parsed.incrementAndGet();
            return Skins.hash(value);
        });
    }

    private static Map<UUID, String> online(List<UUID> players, String value) {
        Map<UUID, String> online = new LinkedHashMap<>();
        players.forEach(player -> online.put(player, value));
        return online;
    }

    private static List<UUID> players(int count) {
        return Stream.generate(UUID::randomUUID).limit(count).toList();
    }

    @Test
    void anUnchangedValueIsNotParsedAgain() throws IOException {
        Map<UUID, String> online = online(players(1), real(1));
        Skins skins = counting(Duration.ofHours(1));
        for (int i = 0; i < 3; i++) {
            skins.see(online);
            skins.settle();
        }
        skins.close();
        assertEquals(1, parsed.get());
    }

    @ParameterizedTest
    @ValueSource(ints = {501, 600})
    void moreOnlineThanAreKeptCostsNothingWhileNothingChanges(int count) throws IOException {
        Map<UUID, String> online = online(players(count), real(1));
        Skins skins = counting(Duration.ofHours(1));
        skins.see(online);
        skins.settle();
        Skins.Listing first = skins.listing();
        FileTime old = FileTime.fromMillis(1000);
        Files.setLastModifiedTime(file(), old);

        for (int i = 0; i < 5; i++) {
            skins.see(online);
            skins.settle();
        }
        skins.close();
        assertEquals(500, entries(first).size());
        assertEquals(first, skins.listing());
        assertEquals(count, parsed.get());
        assertEquals(old, Files.getLastModifiedTime(file()));
    }

    @Test
    void someoneOnlineTakesThePlaceOfSomeoneWhoLeft() throws IOException {
        List<UUID> players = players(501);
        Skins skins = counting(Duration.ofHours(1));
        skins.see(online(players, real(1)));
        skins.settle();
        assertTrue(!entries(skins.listing()).containsKey(players.get(500).toString()));

        skins.see(online(players.subList(1, 501), real(1)));
        skins.close();
        assertTrue(entries(skins.listing()).containsKey(players.get(500).toString()));
        assertTrue(!entries(skins.listing()).containsKey(players.get(0).toString()));
        assertEquals(501, parsed.get());
    }

    /** Some mods give the same value at every login. */
    @Test
    void aPlayerPushedOutComesBackWithTheSameValue() throws IOException {
        List<UUID> players = players(501);
        Skins skins = counting(Duration.ofHours(1));
        for (UUID player : players) {
            skins.see(online(List.of(player), real(1)));
        }
        skins.see(online(players.subList(0, 1), real(1)));
        skins.close();
        assertTrue(entries(skins.listing()).containsKey(players.get(0).toString()));
        assertEquals(501, parsed.get());
    }

    /** A folder where the temporary file goes makes writing fail. */
    private Path blockWriting() throws IOException {
        return Files.createDirectory(dir.resolve("skins.json.tmp"));
    }

    @Test
    void closingWritesWhatCouldNotBeWritten() throws IOException {
        Path block = blockWriting();
        Skins skins = counting(Duration.ofHours(1));
        skins.see(Map.of(UUID.randomUUID(), real(1)));
        skins.settle();
        Files.delete(block);
        skins.close();
        assertEquals(1, entries(seeAndClose(Map.of())).size());
    }

    @Test
    void aFailedWriteIsTriedAgainLater() throws Exception {
        Path block = blockWriting();
        Skins skins = counting(Duration.ofMillis(50));
        skins.see(Map.of(UUID.randomUUID(), real(1)));
        skins.settle();
        Files.delete(block);
        long end = System.nanoTime() + Duration.ofSeconds(20).toNanos();
        while (!Files.exists(file()) && System.nanoTime() < end) {
            Thread.sleep(20);
        }
        assertTrue(Files.exists(file()));
        skins.close();
    }

    @Test
    void newSkinsDoNotHurryTheNextAttempt() throws IOException {
        Path block = blockWriting();
        Skins skins = counting(Duration.ofHours(1));
        skins.see(Map.of(UUID.randomUUID(), real(1)));
        skins.settle();
        Files.delete(block);
        skins.see(Map.of(UUID.randomUUID(), real(2)));
        skins.settle();
        assertTrue(!Files.exists(file()));
        skins.close();
        assertEquals(2, entries(seeAndClose(Map.of())).size());
    }

    @Test
    void aMissingValueIsSkippedAndTheOthersAreTaken() throws IOException {
        UUID broken = UUID.randomUUID();
        UUID alex = UUID.randomUUID();
        Map<UUID, String> seen = new LinkedHashMap<>();
        seen.put(broken, null);
        Skins skins = counting(Duration.ofHours(1));
        skins.see(seen);
        skins.settle();
        // The second sighting is the one that compares with what was remembered of the first.
        seen.put(alex, real(1));
        skins.see(seen);
        skins.close();
        assertEquals(Map.of(alex.toString(), HASH_1), entries(skins.listing()));
    }

    @Test
    void closingDoesNotWaitForTheNextAttempt() throws IOException {
        blockWriting();
        Skins skins = counting(Duration.ofHours(1));
        skins.see(Map.of(UUID.randomUUID(), real(1)));
        skins.settle();
        long start = System.nanoTime();
        skins.close();
        assertTrue(System.nanoTime() - start < Duration.ofSeconds(2).toNanos());
    }

    @Test
    void theOldestUpdatesAreDroppedWhileTheDiskHangs() throws Exception {
        String value = real(1);
        CountDownLatch busy = new CountDownLatch(1);
        CountDownLatch free = new CountDownLatch(1);
        Skins skins = Skins.open(file(), Duration.ofHours(1), textures -> {
            busy.countDown();
            try {
                free.await(20, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                throw new IllegalStateException(e);
            }
            parsed.incrementAndGet();
            return Skins.hash(textures);
        });
        skins.see(Map.of(UUID.randomUUID(), value));
        assertTrue(busy.await(20, TimeUnit.SECONDS));
        // Five more than may wait.
        List<UUID> players = players(1005);
        for (UUID player : players) {
            skins.see(Map.of(player, value));
        }
        free.countDown();
        skins.close();
        assertEquals(1001, parsed.get());
        assertTrue(entries(skins.listing()).containsKey(players.get(1004).toString()));
    }

    @Test
    void theOrderSurvivesARestart() throws IOException {
        String value = real(1);
        UUID[] players = new UUID[500];
        Skins skins = Skins.open(file());
        for (int i = 0; i < 500; i++) {
            players[i] = UUID.randomUUID();
            skins.see(Map.of(players[i], value));
        }
        skins.close();

        UUID newcomer = UUID.randomUUID();
        Map<String, String> entries = entries(seeAndClose(Map.of(newcomer, value)));
        assertEquals(500, entries.size());
        assertTrue(!entries.containsKey(players[0].toString()));
        assertTrue(entries.containsKey(players[499].toString()));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "{\"skins\":",
        "[]",
        "{\"skins\":[{\"uuid\":\"nope\",\"skin\":\"" + HASH_1 + "\"}]}",
        "{\"skins\":[{\"uuid\":\"b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405\",\"skin\":\"../x\"}]}",
    })
    void aBrokenFileStartsEmpty(String content) throws IOException {
        Files.writeString(file(), content);
        Skins skins = Skins.open(file());
        assertEquals(Map.of(), entries(skins.listing()));
        skins.close();

        UUID alex = UUID.randomUUID();
        seeAndClose(Map.of(alex, real(1)));
        assertEquals(Map.of(alex.toString(), HASH_1), entries(seeAndClose(Map.of())));
    }

    @Test
    void theFileHoldsNothingButUuidsAndHashes() throws IOException {
        UUID alex = UUID.randomUUID();
        seeAndClose(Map.of(alex, real(1)));
        JsonObject root = JsonParser.parseString(Files.readString(file())).getAsJsonObject();
        assertEquals("{\"skins\":[{\"uuid\":\"" + alex + "\",\"skin\":\"" + HASH_1 + "\"}]}",
                root.toString());
    }
}
