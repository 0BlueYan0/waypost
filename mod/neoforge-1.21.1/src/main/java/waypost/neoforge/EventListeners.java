package waypost.neoforge;

import java.util.function.Consumer;
import java.util.function.Supplier;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.GameRules;
import net.minecraft.world.scores.PlayerTeam;
import net.minecraft.world.scores.Team;
import net.neoforged.bus.api.EventPriority;
import net.neoforged.bus.api.IEventBus;
import net.neoforged.neoforge.common.util.FakePlayer;
import net.neoforged.neoforge.event.ServerChatEvent;
import net.neoforged.neoforge.event.entity.living.LivingDeathEvent;
import net.neoforged.neoforge.event.entity.player.AdvancementEvent;
import net.neoforged.neoforge.event.entity.player.PlayerEvent;
import net.neoforged.neoforge.event.tick.ServerTickEvent;
import waypost.common.EventType;
import waypost.common.PlayerRef;

/** What the server announces, passed on to the timeline. */
final class EventListeners {
    private static final int SNAPSHOT_TICKS = 20;

    private final Supplier<WaypostMod.Running> running;

    EventListeners(Supplier<WaypostMod.Running> running) {
        this.running = running;
    }

    void register(IEventBus bus) {
        bus.addListener(ServerTickEvent.Post.class, this::tick);
        bus.addListener(PlayerEvent.PlayerLoggedInEvent.class, this::login);
        bus.addListener(PlayerEvent.PlayerLoggedOutEvent.class, this::logout);
        // Lowest, to see what other mods cancel. Cancelled events are not received.
        bus.addListener(EventPriority.LOWEST, false, ServerChatEvent.class, this::chat);
        bus.addListener(EventPriority.LOWEST, false, LivingDeathEvent.class, this::death);
        bus.addListener(AdvancementEvent.AdvancementEarnEvent.class, this::advancement);
    }

    private void tick(ServerTickEvent.Post event) {
        handle("read the player lists", waypost -> {
            if (event.getServer().getTickCount() % SNAPSHOT_TICKS == 0) {
                refresh(waypost, null);
            }
        });
    }

    private void login(PlayerEvent.PlayerLoggedInEvent event) {
        player(event.getEntity(), "record a login", (waypost, player) -> {
            PlayerRef ref = GameText.ref(player);
            // Every player, paired or not: a name that changed hands must not reach the old owner.
            waypost.devices().submit(() -> {
                waypost.core().devices().rename(ref);
                return ref;
            }, done -> {});
            waypost.core().record(GameText.event(EventType.JOIN, player, null, null));
            refresh(waypost, null);
        });
    }

    private void logout(PlayerEvent.PlayerLoggedOutEvent event) {
        handle("read the player lists", waypost -> refresh(
                waypost, event.getEntity() instanceof ServerPlayer player ? player : null));
        player(event.getEntity(), "record a logout", (waypost, player) ->
                waypost.core().record(GameText.event(EventType.LEAVE, player, null, null)));
    }

    private void chat(ServerChatEvent event) {
        player(event.getPlayer(), "record a chat message", (waypost, player) ->
                waypost.core().record(GameText.event(
                        EventType.CHAT, player, event.getMessage().getString(), "game")));
    }

    private void death(LivingDeathEvent event) {
        if (!(event.getEntity() instanceof ServerPlayer dead)) {
            return;
        }
        player(dead, "record a death", (waypost, player) -> {
            if (!player.level().getGameRules().getBoolean(GameRules.RULE_SHOWDEATHMESSAGES)) {
                return;
            }
            // A death only a team is told about does not belong on everybody's timeline.
            PlayerTeam team = player.getTeam();
            if (team != null && team.getDeathMessageVisibility() != Team.Visibility.ALWAYS) {
                return;
            }
            waypost.core().record(GameText.event(
                    EventType.DEATH, player, player.getCombatTracker().getDeathMessage()));
        });
    }

    private void advancement(AdvancementEvent.AdvancementEarnEvent event) {
        player(event.getEntity(), "record an advancement", (waypost, player) ->
                event.getAdvancement().value().display()
                        .filter(display -> display.shouldAnnounceChat() && player.level()
                                .getGameRules()
                                .getBoolean(GameRules.RULE_ANNOUNCE_ADVANCEMENTS))
                        .ifPresent(display -> waypost.core().record(GameText.event(
                                EventType.ADVANCEMENT, player, display.getTitle()))));
    }

    /** @param leaving a player who is logging out and still in the list, or {@code null} */
    private void refresh(WaypostMod.Running waypost, ServerPlayer leaving) {
        waypost.bridge().update(leaving);
        waypost.core().seeSkins(waypost.bridge().textures());
    }

    private void handle(String what, Consumer<WaypostMod.Running> action) {
        WaypostMod.Running waypost = running.get();
        if (waypost != null) {
            Safe.run(what, () -> action.accept(waypost));
        }
    }

    private interface PlayerAction {
        void accept(WaypostMod.Running waypost, ServerPlayer player);
    }

    /** Machines of other mods act as fake players, which are nobody's news. */
    private void player(Player entity, String what, PlayerAction action) {
        if (entity instanceof ServerPlayer player && !(player instanceof FakePlayer)) {
            handle(what, waypost -> action.accept(waypost, player));
        }
    }
}
