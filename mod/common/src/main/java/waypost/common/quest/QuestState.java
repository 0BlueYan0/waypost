package waypost.common.quest;

import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * What one player sees.
 *
 * <p>What is in neither of the two is hidden, and must not be sent. That includes the title of a
 * chapter, links to a quest that is not in {@code quests}, and ids in the needs of other quests.
 *
 * @param chapters the ids of the chapters the game lists for the player. A chapter can be hidden
 *                 although its quests are not
 * @param quests   by id. Only quests of {@code chapters}
 */
public record QuestState(Set<String> chapters, Map<String, Entry> quests) {
    public QuestState {
        chapters = Set.copyOf(chapters);
        quests = Map.copyOf(quests);
    }

    /**
     * @param ready     nothing before it is missing, and it is not waiting to be repeated
     * @param percent   0 to 100. A quest is done when {@code done} says so, not at 100
     * @param tasks     the progress of each task, in the order of the book
     * @param unclaimed done, with a reward this player has not taken yet
     */
    public record Entry(boolean done, boolean ready, int percent, List<Long> tasks,
            boolean unclaimed, Hidden hidden) {
        public Entry {
            tasks = List.copyOf(tasks);
        }
    }

    /** What the game keeps from the player although it shows the quest. */
    public enum Hidden {
        NOTHING,
        /** The description. */
        TEXT,
        /** Everything but the title. */
        ALL
    }
}
