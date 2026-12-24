package waypost.common;

import java.util.List;
import java.util.UUID;

/**
 * What the shared code needs from the running game. Called from HTTP threads, so implementations
 * must return at once: reads come from a snapshot, actions are queued for the server thread.
 */
public interface GameBridge {
    String serverName();

    List<PlayerRef> onlinePlayers();

    /** False for banned players, and for players off the whitelist while it is on. */
    boolean isAllowed(UUID player);

    /** Shows a public message that was sent from the app. */
    void broadcastChat(PlayerRef from, String text);

    /** Shows a private message to {@code to} only. */
    void deliverMsg(PlayerRef from, PlayerRef to, String text);
}
