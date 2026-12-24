package waypost.neoforge;

import com.mojang.brigadier.ParseResults;
import com.mojang.brigadier.StringReader;
import com.mojang.brigadier.context.CommandContext;
import com.mojang.brigadier.context.CommandContextBuilder;
import com.mojang.brigadier.context.ParsedCommandNode;
import com.mojang.brigadier.exceptions.CommandSyntaxException;
import java.util.List;
import java.util.Set;
import java.util.function.Supplier;
import net.minecraft.ChatFormatting;
import net.minecraft.commands.CommandSourceStack;
import net.minecraft.commands.arguments.EntityArgument;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerPlayer;
import net.neoforged.bus.api.EventPriority;
import net.neoforged.bus.api.IEventBus;
import net.neoforged.neoforge.common.util.FakePlayer;
import net.neoforged.neoforge.event.CommandEvent;
import waypost.common.PlayerRef;

/**
 * Keeps {@code /msg} for the phones of its two players, and takes one to a paired player who is
 * offline, which the game would answer with "no player was found".
 */
final class MsgInterceptor {
    private static final Set<String> COMMANDS = Set.of("msg", "tell", "w");

    private final Supplier<WaypostMod.Running> running;

    MsgInterceptor(Supplier<WaypostMod.Running> running) {
        this.running = running;
    }

    void register(IEventBus bus) {
        bus.addListener(EventPriority.LOWEST, false, CommandEvent.class, this::command);
    }

    private void command(CommandEvent event) {
        WaypostMod.Running waypost = running.get();
        if (waypost != null) {
            Safe.runPrivately("handle a private message", () -> handle(waypost.router(), event));
        }
    }

    private void handle(MsgRouter router, CommandEvent event) {
        ParseResults<CommandSourceStack> parsed = event.getParseResults();
        CommandContextBuilder<CommandSourceStack> builder = parsed.getContext();
        CommandSourceStack source = builder.getSource();
        // Only what a player types: not the console, command blocks or /execute.
        if (!(source.getEntity() instanceof ServerPlayer sender) || sender instanceof FakePlayer
                || builder.getNodes().isEmpty()
                || !COMMANDS.contains(builder.getNodes().get(0).getNode().getName())
                || parsed.getReader().canRead() || !parsed.getExceptions().isEmpty()) {
            return;
        }
        String input = parsed.getReader().getString();
        // /tell and /w redirect to /msg, so the arguments are in the last context.
        CommandContext<CommandSourceStack> context = builder.build(input).getLastChild();
        if (context.getCommand() == null) {
            return;
        }
        String target = argument(context, input, "targets");
        if (!MsgRouter.namesTheSameAgain(target)) {
            return;
        }
        PlayerRef from = GameText.ref(sender);
        // As typed: resolving a selector in it here may not give what the game then shows.
        String text = argument(context, input, "message");
        try {
            List<PlayerRef> receivers = EntityArgument.getPlayers(context, "targets").stream()
                    .map(GameText::ref)
                    .toList();
            router.online(from, receivers, text);
        } catch (CommandSyntaxException nobodyOnline) {
            String name;
            try {
                // The way the game reads a name, which takes quotes off.
                name = new StringReader(target).readString();
            } catch (CommandSyntaxException unreadable) {
                return;
            }
            router.offline(from, name, text).ifPresent(to -> {
                event.setCanceled(true);
                source.sendSystemMessage(Component
                        .translatable("commands.message.display.outgoing", to.name(), text)
                        .withStyle(ChatFormatting.GRAY, ChatFormatting.ITALIC));
            });
        }
    }

    /** The argument as it was typed. */
    private static String argument(CommandContext<CommandSourceStack> context, String input,
            String name) {
        for (ParsedCommandNode<CommandSourceStack> node : context.getNodes()) {
            if (node.getNode().getName().equals(name)) {
                return node.getRange().get(input);
            }
        }
        throw new IllegalStateException("no argument " + name);
    }
}
