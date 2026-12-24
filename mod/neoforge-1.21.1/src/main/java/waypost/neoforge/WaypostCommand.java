package waypost.neoforge;

import static net.minecraft.commands.Commands.argument;
import static net.minecraft.commands.Commands.literal;

import com.mojang.brigadier.CommandDispatcher;
import com.mojang.brigadier.arguments.StringArgumentType;
import com.mojang.brigadier.exceptions.CommandSyntaxException;
import java.io.UncheckedIOException;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.List;
import java.util.Optional;
import java.util.function.BiConsumer;
import java.util.function.Supplier;
import net.minecraft.commands.CommandSourceStack;
import net.minecraft.network.chat.ClickEvent;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerPlayer;
import waypost.common.PlayerRef;
import waypost.common.auth.DeviceStore;

/**
 * {@code /waypost}, for every player and only about their own phones. Answers go to the player
 * alone, not through command feedback, which admins see and a game rule can turn off.
 */
final class WaypostCommand {
    private enum Revoked { DONE, NOT_FOUND, NOT_SAVED }

    private final Supplier<WaypostMod.Running> running;

    WaypostCommand(Supplier<WaypostMod.Running> running) {
        this.running = running;
    }

    void register(CommandDispatcher<CommandSourceStack> dispatcher) {
        dispatcher.register(literal("waypost")
                .requires(CommandSourceStack::isPlayer)
                .then(literal("pair").executes(c -> run(c.getSource(), this::pair)))
                .then(literal("devices")
                        .executes(c -> run(c.getSource(), this::list))
                        .then(literal("revoke")
                                .then(argument("id", StringArgumentType.word())
                                        .executes(c -> {
                                            String id = StringArgumentType.getString(c, "id");
                                            return run(c.getSource(), (waypost, player) ->
                                                    revoke(waypost, player, id));
                                        })))));
    }

    private int run(CommandSourceStack source,
            BiConsumer<WaypostMod.Running, ServerPlayer> action) throws CommandSyntaxException {
        ServerPlayer player = source.getPlayerOrException();
        WaypostMod.Running waypost = running.get();
        if (waypost == null) {
            player.sendSystemMessage(Component.literal(replies(player).unavailable()));
            return 0;
        }
        Safe.run("run /waypost", () -> action.accept(waypost, player));
        return 1;
    }

    private void pair(WaypostMod.Running waypost, ServerPlayer player) {
        Optional<String> problem = waypost.config().pairingProblem();
        if (problem.isPresent()) {
            say(player, replies(player).cannotPair(problem.get()));
            return;
        }
        PlayerRef ref = GameText.ref(player);
        answer(waypost, player, () -> waypost.core().createPairLink(ref), (now, link) -> {
            say(now, replies(now).pairLink());
            // Clickable, and never logged.
            now.sendSystemMessage(Component.literal(link).withStyle(style -> style
                    .withUnderlined(true)
                    .withClickEvent(new ClickEvent(ClickEvent.Action.OPEN_URL, link))));
        });
    }

    private void list(WaypostMod.Running waypost, ServerPlayer player) {
        PlayerRef ref = GameText.ref(player);
        answer(waypost, player, () -> waypost.core().devices().list(ref.uuid()), (now, devices) -> {
            if (devices.isEmpty()) {
                say(now, replies(now).noDevices());
                return;
            }
            say(now, replies(now).devices());
            for (DeviceStore.Device device : devices) {
                LocalDate added = LocalDate.ofInstant(
                        Instant.ofEpochMilli(device.createdAt()), ZoneId.systemDefault());
                say(now, device.id() + "  " + added + "  " + device.name());
            }
        });
    }

    private void revoke(WaypostMod.Running waypost, ServerPlayer player, String id) {
        PlayerRef ref = GameText.ref(player);
        answer(waypost, player, () -> {
            try {
                return waypost.core().devices().revoke(ref.uuid(), id)
                        ? Revoked.DONE : Revoked.NOT_FOUND;
            } catch (UncheckedIOException e) {
                Safe.LOG.error("Cannot save that a device was removed", e);
                return Revoked.NOT_SAVED;
            }
        }, (now, result) -> say(now, switch (result) {
            case DONE -> replies(now).revoked();
            case NOT_FOUND -> replies(now).notFound();
            case NOT_SAVED -> replies(now).notSaved();
        }));
    }

    /** Does the work away from the server thread and answers the player, if they are still on. */
    private <T> void answer(WaypostMod.Running waypost, ServerPlayer player, Supplier<T> work,
            BiConsumer<ServerPlayer, T> reply) {
        waypost.devices().<Optional<T>>submit(() -> {
            try {
                return Optional.of(work.get());
            } catch (RuntimeException e) {
                Safe.LOG.error("Cannot run /waypost", e);
                return Optional.empty();
            }
        }, result -> {
            ServerPlayer now = player.server.getPlayerList().getPlayer(player.getUUID());
            if (now == null) {
                return;
            }
            result.ifPresentOrElse(value -> reply.accept(now, value),
                    () -> say(now, replies(now).failed()));
        });
    }

    private static Replies replies(ServerPlayer player) {
        return Replies.in(player.clientInformation().language());
    }

    private static void say(ServerPlayer player, String text) {
        player.sendSystemMessage(Component.literal(text));
    }
}
