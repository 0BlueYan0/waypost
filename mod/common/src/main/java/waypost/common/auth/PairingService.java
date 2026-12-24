package waypost.common.auth;

import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.util.Base64;
import java.util.HashMap;
import java.util.Iterator;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.UUID;
import java.util.regex.Pattern;
import waypost.common.PlayerRef;

/** The one-time link and code a player uses to add a phone. Kept in memory only. */
public final class PairingService {
    /** Without 0, 1, I, L and O, which are easy to mistake for each other. */
    private static final String ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
    private static final int CODE_LENGTH = 8;
    private static final long LIFETIME = Duration.ofMinutes(5).toMillis();
    private static final Pattern IGNORED = Pattern.compile("[\\s\\p{Z}-]");

    public record Offer(String link, String code, long expiresAt) {
        @Override
        public String toString() {
            return "Offer[expiresAt=" + expiresAt + "]";
        }
    }

    private record Pending(PlayerRef player, Offer offer) {}

    private final DeviceStore devices;
    private final Clock clock;
    private final SecureRandom random;
    /** At most one per player. */
    private final Map<UUID, Pending> pending = new HashMap<>();

    public PairingService(DeviceStore devices, Clock clock, SecureRandom random) {
        this.devices = devices;
        this.clock = clock;
        this.random = random;
    }

    /** A new link and code for the player. Their earlier ones stop working. */
    public synchronized Offer create(PlayerRef player) {
        removeExpired();
        pending.remove(player.uuid());
        String code;
        do {
            code = newCode();
        } while (find(code).isPresent());
        byte[] link = new byte[16];
        random.nextBytes(link);
        Offer offer = new Offer(Base64.getUrlEncoder().withoutPadding().encodeToString(link),
                code, clock.millis() + LIFETIME);
        pending.put(player.uuid(), new Pending(player, offer));
        devices.expect(player);
        return offer;
    }

    public synchronized Optional<Offer> byLink(String link) {
        removeExpired();
        return pending.values().stream()
                .map(Pending::offer)
                .filter(offer -> offer.link().equals(link))
                .findFirst();
    }

    /**
     * Exchanges a code for a device token. Empty for a wrong, used or expired code alike, so that a
     * guess learns nothing.
     *
     * @throws java.io.UncheckedIOException if the device cannot be saved; the code stays usable
     */
    public synchronized Optional<DeviceStore.Issued> claim(String code, String deviceName) {
        removeExpired();
        if (code == null) {
            return Optional.empty();
        }
        String typed = IGNORED.matcher(code).replaceAll("").toUpperCase(Locale.ROOT);
        Optional<Pending> found = find(typed);
        if (found.isEmpty()) {
            return Optional.empty();
        }
        PlayerRef player = found.get().player();
        DeviceStore.Issued issued = devices.add(
                player, Objects.requireNonNullElse(deviceName, ""), clock.millis(), random);
        pending.remove(player.uuid());
        devices.forget(player.uuid());
        return Optional.of(issued);
    }

    synchronized int pendingOffers() {
        return pending.size();
    }

    private Optional<Pending> find(String code) {
        return pending.values().stream().filter(p -> p.offer().code().equals(code)).findFirst();
    }

    private String newCode() {
        StringBuilder code = new StringBuilder(CODE_LENGTH);
        for (int i = 0; i < CODE_LENGTH; i++) {
            // nextInt with a bound has no modulo bias.
            code.append(ALPHABET.charAt(random.nextInt(ALPHABET.length())));
        }
        return code.toString();
    }

    private void removeExpired() {
        long now = clock.millis();
        for (Iterator<Pending> it = pending.values().iterator(); it.hasNext(); ) {
            Pending next = it.next();
            if (now >= next.offer().expiresAt()) {
                devices.forget(next.player().uuid());
                it.remove();
            }
        }
    }
}
