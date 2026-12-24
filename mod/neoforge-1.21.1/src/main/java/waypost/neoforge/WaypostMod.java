package waypost.neoforge;

import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import net.minecraft.server.MinecraftServer;
import net.neoforged.api.distmarker.Dist;
import net.neoforged.fml.ModList;
import net.neoforged.fml.common.Mod;
import net.neoforged.fml.loading.FMLPaths;
import net.neoforged.neoforge.common.NeoForge;
import net.neoforged.neoforge.event.RegisterCommandsEvent;
import net.neoforged.neoforge.event.server.ServerStartedEvent;
import net.neoforged.neoforge.event.server.ServerStoppingEvent;
import waypost.common.EventType;
import waypost.common.WaypostConfig;
import waypost.common.WaypostCore;

/** Server only: players do not install anything. */
@Mod(value = "waypost", dist = Dist.DEDICATED_SERVER)
public final class WaypostMod {
    /** Everything that exists while Waypost works. */
    record Running(WaypostCore core, WaypostConfig config, NeoForgeBridge bridge,
            DeviceQueue devices, MsgRouter router, ExecutorService discordThread) {}

    /** {@code null} before the server has started, and if Waypost could not start. */
    private Running running;

    public WaypostMod() {
        new EventListeners(() -> running).register(NeoForge.EVENT_BUS);
        new MsgInterceptor(() -> running).register(NeoForge.EVENT_BUS);
        WaypostCommand command = new WaypostCommand(() -> running);
        NeoForge.EVENT_BUS.addListener(RegisterCommandsEvent.class,
                event -> command.register(event.getDispatcher()));
        NeoForge.EVENT_BUS.addListener(ServerStartedEvent.class,
                event -> Safe.run("start Waypost", () -> start(event.getServer())));
        NeoForge.EVENT_BUS.addListener(ServerStoppingEvent.class,
                event -> Safe.run("stop Waypost", this::stop));
    }

    private void start(MinecraftServer server) {
        WaypostConfig config =
                WaypostConfig.load(FMLPaths.CONFIGDIR.get().resolve("waypost.properties"));
        ExecutorService discordThread = null;
        DiscordRelay discord = null;
        if (ModList.get().isLoaded("dcintegration")) {
            discordThread = Executors.newSingleThreadExecutor(task -> {
                Thread thread = new Thread(task, "waypost-discord");
                thread.setDaemon(true);
                return thread;
            });
            discord = new DiscordRelay(WaypostMod.class.getClassLoader(), discordThread,
                    Safe.LOG::warn);
        }
        // Reads the player lists before the first request can arrive.
        NeoForgeBridge bridge = new NeoForgeBridge(server, discord);
        WaypostCore core;
        try {
            core = WaypostCore.start(FMLPaths.GAMEDIR.get().resolve("waypost"), config, bridge);
        } catch (IOException e) {
            Safe.LOG.error("Waypost is off until the next start. Check that {}:{} is free.",
                    config.bind(), config.port(), e);
            if (discordThread != null) {
                discordThread.shutdown();
            }
            return;
        }
        DeviceQueue devices = new DeviceQueue(server::execute);
        running = new Running(core, config, bridge, devices,
                new MsgRouter(core::findPaired, core::recordMsg), discordThread);
        core.record(GameText.event(EventType.SERVER_START, null, null, null));
        Safe.LOG.info("Waypost listens on {}:{}", config.bind(), core.port());
    }

    private void stop() {
        Running waypost = running;
        if (waypost == null) {
            return;
        }
        running = null;
        waypost.core().record(GameText.event(EventType.SERVER_STOP, null, null, null));
        waypost.bridge().close();
        waypost.devices().close();
        if (waypost.discordThread() != null) {
            waypost.discordThread().shutdown();
        }
        waypost.core().close();
    }
}
