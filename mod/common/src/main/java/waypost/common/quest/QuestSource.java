package waypost.common.quest;

import java.util.UUID;
import java.util.concurrent.CompletableFuture;

/**
 * Reads the quests from the running game. Called from HTTP threads and returns at once: the game
 * may only be read on its own thread, a little in every tick.
 */
public interface QuestSource {
    /**
     * Everything that is the same for all players, hidden quests included. It fails if the quests
     * cannot be read.
     *
     * @param language of the protocol, {@code zh-Hant} or {@code en}
     */
    CompletableFuture<QuestBook> book(String language);

    /**
     * What one player sees, also while they are not in the game. A player without a team or without
     * progress gets a state too, and nothing is created for them.
     */
    CompletableFuture<QuestState> state(UUID player);

    /** Changes when a book that was read before no longer fits the game. */
    long revision();
}
