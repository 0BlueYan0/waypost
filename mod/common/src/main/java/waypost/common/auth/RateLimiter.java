package waypost.common.auth;

import java.time.Clock;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.HashMap;
import java.util.Map;

/** At most {@code max} uses per key in any period as long as the window. */
public final class RateLimiter {
    private final int max;
    private final long window;
    private final Clock clock;
    private final Map<String, Deque<Long>> uses = new HashMap<>();
    private long sweptAt;

    public RateLimiter(int max, Duration window, Clock clock) {
        this.max = max;
        this.window = window.toMillis();
        this.clock = clock;
        this.sweptAt = clock.millis();
    }

    /** Takes one use of the key, unless none is left. */
    public synchronized boolean tryAcquire(String key) {
        long now = clock.millis();
        sweep(now);
        if (used(key, now) >= max) {
            return false;
        }
        uses.computeIfAbsent(key, k -> new ArrayDeque<>()).add(now);
        return true;
    }

    /**
     * Whether a use is left, without taking it. For limits that only count failures: the caller has
     * to refuse before it checks a guess, or a right guess would still get through.
     */
    public synchronized boolean canAcquire(String key) {
        long now = clock.millis();
        sweep(now);
        return used(key, now) < max;
    }

    /**
     * Seconds until the key has a use again, for telling a caller that was just refused. Rounded up,
     * and at least 1, as a use may have become free since the refusal.
     */
    public synchronized long secondsUntilFree(String key) {
        long now = clock.millis();
        if (used(key, now) < max) {
            return 1;
        }
        // Uses are in the order they were taken, so the first one expires first.
        long left = uses.get(key).getFirst() + window - now;
        return (left + 999) / 1000;
    }

    synchronized int trackedKeys() {
        return uses.size();
    }

    private int used(String key, long now) {
        Deque<Long> times = uses.get(key);
        if (times == null) {
            return 0;
        }
        times.removeIf(time -> isPast(time, now));
        return times.size();
    }

    /** A time ahead of now means the clock was set back. Keeping it would block the key for long. */
    private boolean isPast(long time, long now) {
        return now - time >= window || time > now;
    }

    /** Once per window, so that keys nobody asks about again do not stay forever. */
    private void sweep(long now) {
        if (isPast(sweptAt, now)) {
            sweptAt = now;
            uses.values().removeIf(times -> {
                times.removeIf(time -> isPast(time, now));
                return times.isEmpty();
            });
        }
    }
}
