package waypost.neoforge;

import java.util.List;
import java.util.Optional;
import java.util.function.Function;
import waypost.common.PlayerRef;

/** What happens to a {@code /msg} typed in the game. Private messages only ever go to these two. */
final class MsgRouter {
    interface Recorder {
        void record(PlayerRef from, PlayerRef to, String text, String source);
    }

    private final Function<String, Optional<PlayerRef>> findPaired;
    private final Recorder recorder;

    MsgRouter(Function<String, Optional<PlayerRef>> findPaired, Recorder recorder) {
        this.findPaired = findPaired;
        this.recorder = recorder;
    }

    /**
     * Whether the game is bound to name the same receivers when it reads them again. A selector with
     * options, or one from another mod, may pick anew, and a private message must never be kept for
     * somebody who did not get it.
     */
    static boolean namesTheSameAgain(String target) {
        return !target.startsWith("@") || target.equals("@a");
    }

    /** The game delivers the message itself; this only keeps it for the phones. */
    void online(PlayerRef from, List<PlayerRef> receivers, String text) {
        if (text.isBlank()) {
            return;
        }
        for (PlayerRef to : receivers) {
            // /msg @a includes the sender.
            if (!to.uuid().equals(from.uuid())) {
                recorder.record(from, to, text, "game");
            }
        }
    }

    /**
     * For a message the game cannot deliver because nobody it names is online.
     *
     * @return who received it on their phone; empty leaves the command to the game
     */
    Optional<PlayerRef> offline(PlayerRef from, String target, String text) {
        // A selector is not a name, even if somebody is called the same.
        if (text.isBlank() || target.startsWith("@")) {
            return Optional.empty();
        }
        Optional<PlayerRef> to = findPaired.apply(target)
                .filter(found -> !found.uuid().equals(from.uuid()));
        to.ifPresent(found -> recorder.record(from, found, text, "game"));
        return to;
    }
}
