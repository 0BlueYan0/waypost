package waypost.common.auth;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import org.junit.jupiter.api.Test;

class RateLimiterTest {
    /** A clock the tests move by hand. Shared by the other tests of this package. */
    static final class TestClock extends Clock {
        volatile long now = 1_000_000;

        void advance(long millis) {
            now += millis;
        }

        @Override
        public Instant instant() {
            return Instant.ofEpochMilli(now);
        }

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return this;
        }
    }

    private final TestClock clock = new TestClock();
    private final RateLimiter limiter = new RateLimiter(5, Duration.ofSeconds(10), clock);

    private void use(String key, int times) {
        for (int i = 0; i < times; i++) {
            assertTrue(limiter.tryAcquire(key));
        }
    }

    @Test
    void sixthAttemptInTenSecondsIsRefusedUntilTimePasses() {
        use("a", 5);
        assertFalse(limiter.tryAcquire("a"));
        clock.advance(9_999);
        assertFalse(limiter.tryAcquire("a"));
        clock.advance(1);
        use("a", 5);
        assertFalse(limiter.tryAcquire("a"));
    }

    @Test
    void windowSlidesInsteadOfResettingAtOnce() {
        use("a", 1);
        clock.advance(6_000);
        use("a", 4);
        clock.advance(4_000);
        use("a", 1);
        assertFalse(limiter.tryAcquire("a"));
    }

    @Test
    void keysDoNotShareAQuota() {
        use("a", 5);
        assertTrue(limiter.tryAcquire("b"));
    }

    @Test
    void canAcquireOnlyLooks() {
        for (int i = 0; i < 20; i++) {
            assertTrue(limiter.canAcquire("a"));
        }
        use("a", 5);
        assertFalse(limiter.canAcquire("a"));
        clock.advance(10_000);
        assertTrue(limiter.canAcquire("a"));
    }

    @Test
    void forgetsKeysThatAreNoLongerUsed() {
        for (int i = 0; i < 100; i++) {
            limiter.canAcquire("looked-" + i);
        }
        assertEquals(0, limiter.trackedKeys());
        for (int i = 0; i < 100; i++) {
            limiter.tryAcquire("used-" + i);
        }
        clock.advance(10_000);
        limiter.tryAcquire("new");
        assertEquals(1, limiter.trackedKeys());
    }

    @Test
    void clockSetBackDoesNotLockAKeyOut() {
        use("a", 5);
        clock.advance(-3_600_000);
        assertTrue(limiter.tryAcquire("a"));
    }

    @Test
    void theWaitIsUntilTheOldestUseExpiresRoundedUp() {
        use("a", 1);
        clock.advance(3_000);
        use("a", 4);
        assertEquals(7, limiter.secondsUntilFree("a"));
        clock.advance(1);
        assertEquals(7, limiter.secondsUntilFree("a"));
        clock.advance(999);
        assertEquals(6, limiter.secondsUntilFree("a"));
        clock.advance(5_999);
        assertEquals(1, limiter.secondsUntilFree("a"));
        clock.advance(1);
        assertTrue(limiter.tryAcquire("a"));
    }

    /** A use may have become free since the refusal; the header must still ask for a wait. */
    @Test
    void theWaitIsAtLeastOneSecond() {
        assertEquals(1, limiter.secondsUntilFree("a"));
        use("a", 5);
        clock.advance(10_000);
        assertEquals(1, limiter.secondsUntilFree("a"));
    }

    @Test
    void clockSetBackDoesNotGiveALongWait() {
        use("a", 5);
        clock.advance(-3_600_000);
        assertEquals(1, limiter.secondsUntilFree("a"));
        use("a", 5);
        assertEquals(10, limiter.secondsUntilFree("a"));
    }

    @Test
    void parallelCallersGetExactlyTheQuota() throws Exception {
        ExecutorService threads = Executors.newFixedThreadPool(3);
        try {
            List<Callable<Boolean>> calls = new ArrayList<>();
            for (int i = 0; i < 300; i++) {
                calls.add(() -> limiter.tryAcquire("a"));
            }
            int allowed = 0;
            for (Future<Boolean> result : threads.invokeAll(calls)) {
                allowed += result.get() ? 1 : 0;
            }
            assertEquals(5, allowed);
        } finally {
            threads.shutdownNow();
        }
    }
}
