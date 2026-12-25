package waypost.common.http;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Optional;
import waypost.common.auth.DeviceStore;

/**
 * The cookies that open the web map, which cannot send the token of a device with everything it
 * loads. Only in memory, and only their hashes.
 */
final class MapSessions {
    static final Duration AGE = Duration.ofHours(1);
    private static final int PER_DEVICE = 4;

    private record Session(DeviceStore.Device device, long createdAt) {}

    private final Clock clock;
    private final SecureRandom random = new SecureRandom();
    /** By the hash of the cookie, oldest first. */
    private final LinkedHashMap<String, Session> sessions = new LinkedHashMap<>();

    MapSessions(Clock clock) {
        this.clock = clock;
    }

    /** A new cookie for the device. Its oldest one stops working if it has too many. */
    synchronized String create(DeviceStore.Device device) {
        sessions.values().removeIf(this::isExpired);
        long held = sessions.values().stream()
                .filter(s -> s.device().id().equals(device.id()))
                .count();
        for (Iterator<Session> all = sessions.values().iterator();
                held >= PER_DEVICE && all.hasNext(); ) {
            if (all.next().device().id().equals(device.id())) {
                all.remove();
                held--;
            }
        }
        byte[] secret = new byte[32];
        random.nextBytes(secret);
        String cookie = Base64.getUrlEncoder().withoutPadding().encodeToString(secret);
        sessions.put(hash(cookie), new Session(device, clock.millis()));
        return cookie;
    }

    /** The device the cookie was made for. The caller checks that it may still be used. */
    synchronized Optional<DeviceStore.Device> device(String cookie) {
        Session session = sessions.get(hash(cookie));
        return session == null || isExpired(session)
                ? Optional.empty()
                : Optional.of(session.device());
    }

    private boolean isExpired(Session session) {
        return clock.millis() - session.createdAt() >= AGE.toMillis();
    }

    private static String hash(String cookie) {
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            return HexFormat.of().formatHex(digest.digest(cookie.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e); // every Java has SHA-256
        }
    }
}
