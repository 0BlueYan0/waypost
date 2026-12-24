package waypost.neoforge;

import java.util.Arrays;
import java.util.List;
import net.minecraft.network.chat.Component;
import net.minecraft.network.chat.contents.TranslatableContents;
import net.minecraft.server.level.ServerPlayer;
import waypost.common.Event;
import waypost.common.EventType;
import waypost.common.PlayerRef;

/** Turns what the game has into what the protocol sends. */
final class GameText {
    private GameText() {}

    static PlayerRef ref(ServerPlayer player) {
        return new PlayerRef(player.getUUID(), player.getGameProfile().getName());
    }

    static Event event(EventType type, ServerPlayer player, String text, String source) {
        return new Event(0, System.currentTimeMillis(), type,
                player == null ? null : ref(player), null, text, null, null, source);
    }

    /** With the translation key, so that apps can show it in their language. */
    static Event event(EventType type, ServerPlayer player, Component message) {
        String key = null;
        List<String> args = null;
        if (message.getContents() instanceof TranslatableContents translatable) {
            key = translatable.getKey();
            args = Arrays.stream(translatable.getArgs())
                    .map(arg -> arg instanceof Component component
                            ? component.getString() : String.valueOf(arg))
                    .toList();
        }
        return new Event(0, System.currentTimeMillis(), type, ref(player), null,
                message.getString(), key, args, null);
    }
}
