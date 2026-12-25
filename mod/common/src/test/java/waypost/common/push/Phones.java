package waypost.common.push;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import waypost.common.GameBridge;
import waypost.common.PlayerRef;
import waypost.common.auth.DeviceStore;
import waypost.common.auth.PairingService;

/** Paired devices, their settings and a fake game, without a server. */
final class Phones {
    static final class Game implements GameBridge {
        final List<PlayerRef> online = new CopyOnWriteArrayList<>();
        final Set<UUID> banned = ConcurrentHashMap.newKeySet();

        @Override
        public String serverName() {
            return "Example Server";
        }

        @Override
        public List<PlayerRef> onlinePlayers() {
            return new ArrayList<>(online);
        }

        @Override
        public boolean isAllowed(UUID player) {
            return !banned.contains(player);
        }

        @Override
        public void broadcastChat(PlayerRef from, String text) {}

        @Override
        public void deliverMsg(PlayerRef from, PlayerRef to, String text) {}
    }

    static final class Time extends Clock {
        private volatile long now = 1_000_000_000L;

        void advance(Duration by) {
            now += by.toMillis();
        }

        @Override
        public long millis() {
            return now;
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

    final Game game = new Game();
    final Time clock = new Time();
    final DeviceStore devices;
    final PushStore store;
    private final PairingService pairing;

    Phones(Path dir) throws IOException {
        devices = DeviceStore.open(dir.resolve("devices.json"));
        store = PushStore.open(dir.resolve("push.json"));
        pairing = new PairingService(devices, clock, new SecureRandom());
    }

    /** @return the id of the new device */
    String pair(PlayerRef player) {
        return pairing.claim(pairing.create(player).code(), "Phone").orElseThrow().device().id();
    }

    void settings(String device, PushStore.Settings settings) {
        try {
            store.put(settings);
        } catch (UncheckedIOException e) {
            throw new IllegalStateException(device, e);
        }
    }
}
