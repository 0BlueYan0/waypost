package waypost.probe;

import com.mojang.authlib.GameProfile;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import net.minecraft.commands.Commands;
import net.minecraft.resources.ResourceLocation;
import net.minecraft.server.level.ServerLevel;
import net.neoforged.api.distmarker.Dist;
import net.neoforged.fml.common.Mod;
import net.neoforged.neoforge.common.NeoForge;
import net.neoforged.neoforge.common.util.FakePlayer;
import net.neoforged.neoforge.common.util.FakePlayerFactory;
import net.neoforged.neoforge.event.CommandEvent;
import net.neoforged.neoforge.event.RegisterCommandsEvent;
import net.neoforged.neoforge.event.ServerChatEvent;
import net.neoforged.neoforge.event.entity.living.LivingDeathEvent;
import net.neoforged.neoforge.event.entity.player.AdvancementEvent;
import net.neoforged.neoforge.event.entity.player.PlayerEvent;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Only for the end to end test, never shipped. Does what other mods do and Waypost has to respect:
 * cancels chat and commands, and acts as a fake player.
 */
@Mod(value = "waypostprobe", dist = Dist.DEDICATED_SERVER)
public final class ProbeMod {
    private static final Logger LOG = LoggerFactory.getLogger("Probe");

    public ProbeMod() {
        // Normal priority, so before Waypost, which listens last.
        NeoForge.EVENT_BUS.addListener(ServerChatEvent.class, event -> {
            if (event.getRawText().startsWith("cancel-chat")) {
                event.setCanceled(true);
            }
        });
        NeoForge.EVENT_BUS.addListener(CommandEvent.class, event -> {
            if (event.getParseResults().getReader().getString().contains("cancel-command")) {
                event.setCanceled(true);
            }
        });
        NeoForge.EVENT_BUS.addListener(RegisterCommandsEvent.class, event -> event.getDispatcher()
                .register(Commands.literal("probe-fake-player")
                        .requires(source -> source.hasPermission(4))
                        .executes(context -> {
                            actAsFakePlayer(context.getSource().getServer().overworld());
                            return 1;
                        })));
    }

    private static void actAsFakePlayer(ServerLevel level) {
        UUID id = UUID.nameUUIDFromBytes("probe".getBytes(StandardCharsets.UTF_8));
        FakePlayer fake = FakePlayerFactory.get(level, new GameProfile(id, "ProbeFake"));
        NeoForge.EVENT_BUS.post(new PlayerEvent.PlayerLoggedInEvent(fake));
        NeoForge.EVENT_BUS.post(new LivingDeathEvent(fake, level.damageSources().genericKill()));
        NeoForge.EVENT_BUS.post(new AdvancementEvent.AdvancementEarnEvent(fake, level.getServer()
                .getAdvancements()
                .get(ResourceLocation.withDefaultNamespace("story/mine_stone"))));
        NeoForge.EVENT_BUS.post(new PlayerEvent.PlayerLoggedOutEvent(fake));
        LOG.info("fake player events posted");
    }
}
