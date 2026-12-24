package waypost.common.auth;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.HashSet;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.PlayerRef;

class PairingServiceTest {
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");
    private static final long FIVE_MINUTES = 300_000;

    @TempDir
    Path dir;

    private final RateLimiterTest.TestClock clock = new RateLimiterTest.TestClock();
    private DeviceStore store;
    private PairingService pairing;

    @BeforeEach
    void open() throws IOException {
        store = DeviceStore.open(dir.resolve("devices.json"));
        pairing = new PairingService(store, clock, new SecureRandom());
    }

    @Test
    void codeWorksOnce() {
        PairingService.Offer offer = pairing.create(ALEX);
        DeviceStore.Issued issued = pairing.claim(offer.code(), "Phone").orElseThrow();
        assertEquals(ALEX, issued.player());
        assertEquals(ALEX.uuid(), issued.device().player());
        assertEquals("Phone", issued.device().name());
        assertEquals(clock.now, issued.device().createdAt());
        assertEquals(Optional.empty(), pairing.claim(offer.code(), "Phone"));
        assertEquals(Optional.empty(), pairing.byLink(offer.link()));
    }

    @Test
    void offerExpiresAfterExactlyFiveMinutes() {
        PairingService.Offer offer = pairing.create(ALEX);
        assertEquals(clock.now + FIVE_MINUTES, offer.expiresAt());
        clock.advance(FIVE_MINUTES - 1);
        assertEquals(Optional.of(offer), pairing.byLink(offer.link()));
        clock.advance(1);
        assertEquals(Optional.empty(), pairing.claim(offer.code(), "Phone"));
        assertEquals(Optional.empty(), pairing.byLink(offer.link()));
        assertEquals(0, pairing.pendingOffers());
    }

    @Test
    void expiredOffersOfOtherPlayersAreNotKept() {
        pairing.create(ALEX);
        clock.advance(FIVE_MINUTES);
        pairing.create(SAM);
        assertEquals(1, pairing.pendingOffers());
    }

    @Test
    void codeAndLinkAreRandomAndWellFormed() {
        Set<String> codes = new HashSet<>();
        Set<String> links = new HashSet<>();
        for (int i = 0; i < 200; i++) {
            PairingService.Offer offer = pairing.create(ALEX);
            assertTrue(offer.code().matches("[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{8}"), offer.code());
            assertTrue(offer.link().matches("[A-Za-z0-9_-]{22}"), offer.link());
            assertEquals(16, Base64.getUrlDecoder().decode(offer.link()).length);
            codes.add(offer.code());
            links.add(offer.link());
        }
        assertEquals(200, codes.size());
        assertEquals(200, links.size());
    }

    @Test
    void typedCodeMayHaveLowerCaseSpacesAndHyphens() {
        String code = pairing.create(ALEX).code();
        String typed = " " + code.substring(0, 4).toLowerCase(Locale.ROOT) + " - "
                + code.substring(4).toLowerCase(Locale.ROOT) + "\u3000";
        assertTrue(pairing.claim(typed, "Phone").isPresent());
    }

    @Test
    void wrongMissingAndEmptyCodesGiveNothing() {
        pairing.create(ALEX);
        assertEquals(Optional.empty(), pairing.claim("11111111", "Phone"));
        assertEquals(Optional.empty(), pairing.claim(null, "Phone"));
        assertEquals(Optional.empty(), pairing.claim("", "Phone"));
        assertEquals(Optional.empty(), pairing.byLink(null));
        assertEquals(Optional.empty(), pairing.byLink(""));
    }

    @Test
    void askingAgainCancelsOnlyYourOwnEarlierOffer() {
        PairingService.Offer first = pairing.create(ALEX);
        PairingService.Offer other = pairing.create(SAM);
        PairingService.Offer second = pairing.create(ALEX);
        assertNotEquals(first.code(), second.code());
        assertEquals(Optional.empty(), pairing.byLink(first.link()));
        assertEquals(Optional.empty(), pairing.claim(first.code(), "Phone"));
        assertEquals(Optional.of(other), pairing.byLink(other.link()));
        assertTrue(pairing.claim(second.code(), "Phone").isPresent());
        assertTrue(pairing.claim(other.code(), "Phone").isPresent());
    }

    @Test
    void renameAfterAskingWinsOverTheNameInTheOffer() {
        PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
        PairingService.Offer offer = pairing.create(ALEX);
        store.rename(renamed);
        assertFalse(store.isPaired(ALEX.uuid()));
        assertEquals(renamed, pairing.claim(offer.code(), "Phone").orElseThrow().player());
        assertEquals(Optional.of(renamed), store.findPaired("Robin"));
        assertEquals(Optional.empty(), store.findPaired("Alex"));
    }

    @Test
    void askingUpdatesTheNameOfAPairedPlayer() {
        pairing.claim(pairing.create(ALEX).code(), "Phone");
        PlayerRef renamed = new PlayerRef(ALEX.uuid(), "Robin");
        pairing.create(renamed);
        assertEquals(Optional.of(renamed), store.findPaired("Robin"));
    }

    @Test
    void onlyOneOfTwoSimultaneousClaimsSucceeds() throws Exception {
        ExecutorService threads = Executors.newFixedThreadPool(2);
        try {
            for (int round = 0; round < 50; round++) {
                String code = pairing.create(ALEX).code();
                CyclicBarrier start = new CyclicBarrier(2);
                Future<Boolean> first = threads.submit(() -> claimAt(start, code));
                Future<Boolean> second = threads.submit(() -> claimAt(start, code));
                assertTrue(first.get(30, TimeUnit.SECONDS) ^ second.get(30, TimeUnit.SECONDS));
            }
            assertEquals(50, store.list(ALEX.uuid()).size());
        } finally {
            threads.shutdownNow();
        }
    }

    private boolean claimAt(CyclicBarrier start, String code) throws Exception {
        start.await(30, TimeUnit.SECONDS);
        return pairing.claim(code, "Phone").isPresent();
    }

    @Test
    void toStringHidesLinkAndCode() {
        PairingService.Offer offer = pairing.create(ALEX);
        assertFalse(offer.toString().contains(offer.code()), offer.toString());
        assertFalse(offer.toString().contains(offer.link()), offer.toString());
    }
}
