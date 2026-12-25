package waypost.common;

import java.io.Closeable;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.SecureRandom;
import java.time.Clock;
import java.util.HashMap;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.auth.DeviceStore;
import waypost.common.auth.PairingService;
import waypost.common.http.WaypostServer;
import waypost.common.push.BarkClient;
import waypost.common.push.PushStore;
import waypost.common.push.Pusher;
import waypost.common.store.EventPipeline;
import waypost.common.store.EventStore;
import waypost.common.store.Skins;

/** Everything Waypost does without the game: storage, pairing and the HTTP server. */
public final class WaypostCore implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final int QUEUE_CAPACITY = 1000;

    private final WaypostConfig config;
    private final Clock clock;
    private final DeviceStore devices;
    private final PairingService pairing;
    private final EventStore events;
    private final Skins skins;
    private final PushStore pushStore;
    private Pusher pusher;
    /** Who each pairing link is for, which the page shows. At most one per player. */
    private final Map<String, PlayerRef> links = new HashMap<>();
    private WaypostServer server;
    private EventPipeline pipeline;
    private ScheduledExecutorService cleanup;
    private boolean closed;

    private WaypostCore(WaypostConfig config, Clock clock, DeviceStore devices, EventStore events,
            Skins skins, PushStore pushStore) {
        this.pushStore = pushStore;
        this.config = config;
        this.clock = clock;
        this.devices = devices;
        this.events = events;
        this.skins = skins;
        this.pairing = new PairingService(devices, clock, new SecureRandom());
    }

    /**
     * @throws IOException if the address cannot be used or a file cannot be opened. Nothing is left
     *     running or open then.
     */
    public static WaypostCore start(Path dataDir, WaypostConfig config, GameBridge game)
            throws IOException {
        return start(dataDir, config, game, WaypostServer.Tuning.DEFAULT);
    }

    /** With other intervals and limits, for tests. */
    public static WaypostCore start(Path dataDir, WaypostConfig config, GameBridge game,
            WaypostServer.Tuning tuning) throws IOException {
        return start(dataDir, config, game, tuning, new BarkClient());
    }

    /** With another way to reach Bark, for tests. */
    public static WaypostCore start(Path dataDir, WaypostConfig config, GameBridge game,
            WaypostServer.Tuning tuning, BarkClient bark) throws IOException {
        WaypostCore core = null;
        EventStore events = null;
        boolean started = false;
        try {
            Files.createDirectories(dataDir);
            events = EventStore.open(
                    dataDir.resolve("events"), config.retentionDays(), tuning.clock());
            DeviceStore devices = DeviceStore.open(dataDir.resolve("devices.json"));
            UUID id = serverId(dataDir.resolve("server-id"));
            Skins skins = Skins.open(dataDir.resolve("skins.json"));
            PushStore pushStore = PushStore.open(dataDir.resolve("push.json"));
            core = new WaypostCore(config, tuning.clock(), devices, events, skins, pushStore);
            core.run(game, id, tuning, bark);
            started = true;
            return core;
        } catch (RuntimeException e) {
            // The game server catches IOException to start without Waypost.
            throw new IOException("Cannot start Waypost", e);
        } finally {
            if (!started) {
                if (core != null) {
                    core.close();
                } else if (events != null) {
                    events.close();
                }
            }
        }
    }

    private void run(GameBridge game, UUID id, WaypostServer.Tuning tuning, BarkClient bark)
            throws IOException {
        // Binds first, which is what most likely fails, before there is any thread to stop.
        server = new WaypostServer(
                this, config, game, id, events, pairing, this::pairView, tuning);
        pusher = new Pusher(pushStore, devices, game, skins, id, clock, bark);
        pipeline = new EventPipeline(events, QUEUE_CAPACITY, event -> {
            server.publish(event);
            pusher.offer(event);
        });
        cleanup = Executors.newSingleThreadScheduledExecutor(task -> {
            Thread thread = new Thread(task, "waypost-cleanup");
            thread.setDaemon(true);
            return thread;
        });
        cleanup.scheduleAtFixedRate(() -> {
            try {
                tuning.beforeCleanup().run();
                events.deleteExpired();
            } catch (Throwable e) {
                // A task that throws is never run again.
                LOG.error("Cannot delete expired events", e);
            }
        }, 0, tuning.cleanupPeriod().toMillis(), TimeUnit.MILLISECONDS);
        server.start();
    }

    private static UUID serverId(Path file) throws IOException {
        try {
            // Not readString: bytes that are not UTF-8 are broken content, not a read failure.
            String text = new String(Files.readAllBytes(file), StandardCharsets.UTF_8).trim();
            try {
                UUID id = UUID.fromString(text);
                // fromString also accepts shortened forms.
                if (id.toString().equalsIgnoreCase(text)) {
                    return id;
                }
            } catch (IllegalArgumentException e) {
                // Replaced below.
            }
            LOG.error("{} is broken, using a new server id. Apps will see a new server.",
                    file.getFileName());
        } catch (NoSuchFileException e) {
            // The first start.
        }
        UUID id = UUID.randomUUID();
        Path temporary = file.resolveSibling(file.getFileName() + ".tmp");
        Files.writeString(temporary, id.toString());
        Files.move(temporary, file,
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        return id;
    }

    /** The port in use, which differs from the setting when that is 0. */
    public int port() {
        return server.port();
    }

    /** Stores a public event. Safe on the game thread: does not wait for the disk or throw. */
    public void record(Event withoutSeq) {
        try {
            pipeline.offer(withoutSeq);
        } catch (RuntimeException e) {
            LOG.error("Cannot record an event", e);
        }
    }

    /**
     * Stores a private message if its sender or receiver has paired. Safe on the game thread: does
     * not wait for the disk or throw.
     */
    public void recordMsg(PlayerRef from, PlayerRef to, String text, String source) {
        try {
            if (from.uuid().equals(to.uuid())
                    || !(devices.isPaired(from.uuid()) || devices.isPaired(to.uuid()))) {
                return;
            }
            pipeline.offer(new Event(
                    0, clock.millis(), EventType.MSG, from, to, text, null, null, source));
        } catch (RuntimeException e) {
            // Without the exception message, which could quote the private message.
            LOG.error("Cannot record a private message: {}", e.getClass().getName());
        }
    }

    /** Safe on the game thread: does not wait for the disk or throw. */
    public Optional<PlayerRef> findPaired(String name) {
        return devices.findPaired(name);
    }

    /**
     * Takes the {@code textures} values of players who are in the game. Safe on the game thread:
     * does not parse, wait for the disk or throw.
     */
    public void seeSkins(Map<UUID, String> textures) {
        try {
            skins.see(textures);
        } catch (RuntimeException e) {
            LOG.error("Cannot record the skins of players", e);
        }
    }

    public Skins skins() {
        return skins;
    }

    /** Notifications, and their settings for each device. */
    public Pusher pusher() {
        return pusher;
    }

    /**
     * A one-time link to a page that adds a phone for the player. The player's earlier link stops
     * working. May write a file, so it must not be called on the game's main thread.
     *
     * @throws IllegalStateException if the settings do not allow pairing; the message says why
     */
    public String createPairLink(PlayerRef player) {
        config.pairingProblem().ifPresent(problem -> {
            throw new IllegalStateException(problem);
        });
        synchronized (links) {
            String link = pairing.create(player).link();
            links.values().removeIf(other -> other.uuid().equals(player.uuid()));
            links.put(link, player);
            return config.publicUrl() + "/pair/" + link;
        }
    }

    private Optional<WaypostServer.PairView> pairView(String link) {
        synchronized (links) {
            PlayerRef player = links.get(link);
            if (player == null) {
                return Optional.empty();
            }
            Optional<PairingService.Offer> offer = pairing.byLink(link);
            if (offer.isEmpty()) {
                links.remove(link);
            }
            return offer.map(o -> new WaypostServer.PairView(player.name(), o.code()));
        }
    }

    /**
     * The paired devices. Methods that change them write a file and must not be called on the game's
     * main thread.
     */
    public DeviceStore devices() {
        return devices;
    }

    /** Stops the server, after storing and sending the events that are still waiting. */
    @Override
    public synchronized void close() {
        if (closed) {
            return;
        }
        closed = true;
        // Before the server, which would wait for the requests that wait for them.
        if (pusher != null) {
            pusher.stopTests();
        }
        if (server != null) {
            server.stopAccepting();
        }
        if (pipeline != null) {
            pipeline.close();
        }
        if (server != null) {
            server.close();
        }
        if (pusher != null) {
            pusher.close();
        }
        if (cleanup != null) {
            cleanup.shutdown();
        }
        skins.close();
        try {
            events.close();
        } catch (UncheckedIOException e) {
            LOG.warn("Cannot close the event store", e);
        }
    }
}
