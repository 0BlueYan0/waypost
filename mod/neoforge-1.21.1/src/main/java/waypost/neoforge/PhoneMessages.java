package waypost.neoforge;

import java.util.concurrent.Executor;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import waypost.common.PlayerRef;

/**
 * Messages sent from the app, on their way into the game. The shared code has already stored them,
 * so they are only shown here.
 */
final class PhoneMessages {
    interface Whisper {
        void show(PlayerRef from, PlayerRef to, String text);
    }

    private final Executor gameThread;
    private final Consumer<String> everyone;
    private final Whisper whisper;
    private final BiConsumer<PlayerRef, String> discord;

    PhoneMessages(Executor gameThread, Consumer<String> everyone, Whisper whisper,
            BiConsumer<PlayerRef, String> discord) {
        this.gameThread = gameThread;
        this.everyone = everyone;
        this.whisper = whisper;
        this.discord = discord;
    }

    void broadcastChat(PlayerRef from, String text) {
        String line = "[手機] " + from.name() + ": " + text;
        // Discord too is told from the game thread: it asks what the player may do.
        gameThread.execute(() -> {
            Safe.run("show a message from the app", () -> everyone.accept(line));
            Safe.run("pass a message to Discord", () -> discord.accept(from, text));
        });
    }

    /** Never goes anywhere but to the receiver. */
    void deliverMsg(PlayerRef from, PlayerRef to, String text) {
        gameThread.execute(() -> Safe.runPrivately("show a private message",
                () -> whisper.show(from, to, text)));
    }
}
