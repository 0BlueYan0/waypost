package waypost.common.quest;

import java.util.List;

/**
 * The quests as the game has them, in one language, with everything that is hidden from some
 * players. Only {@link QuestState} says what a player may see, so nothing of this may be sent
 * without it.
 *
 * <p>All lists are in the order of the game.
 */
public record QuestBook(List<Group> groups, List<Chapter> chapters) {
    public QuestBook {
        groups = List.copyOf(groups);
        chapters = List.copyOf(chapters);
    }

    /**
     * What something is called.
     *
     * @param text with the color codes of the game, or null if it has no name
     * @param key  the translation key {@code text} comes from, or null if the owner wrote it
     */
    public record Name(String text, String key) {
        public static final Name NONE = new Name(null, null);
    }

    public record Group(String id, Name title) {}

    /** @param group null for the chapters before all groups */
    public record Chapter(String id, Name title, String group, List<Quest> quests, List<Link> links) {
        public Chapter {
            quests = List.copyOf(quests);
            links = List.copyOf(links);
        }
    }

    /**
     * @param x           of the centre, like {@code y}
     * @param needs       ids of quests, also of other chapters. A need that is a task stands for its
     *                    quest, any other that is not a quest is left out
     * @param enough      how many of {@code needs} it takes, or 0 for all. Not sent if hidden needs
     *                    leave no more than that
     * @param lines       those of {@code needs} the game draws a line to
     * @param item        the id of the item it is shown with, such as {@code create:clutch}, or null.
     *                    Also null for a picture the owner of the server chose from a file
     * @param description the subtitle first, if there is one, then the lines with the color codes, pictures and page breaks of FTB Quests
     */
    public record Quest(String id, Name title, double x, double y, String shape, double size,
            List<String> needs, int enough, List<String> lines, String item, boolean repeat,
            boolean optional,
            List<Task> tasks, List<Reward> rewards, List<String> description) {
        public Quest {
            needs = List.copyOf(needs);
            lines = List.copyOf(lines);
            tasks = List.copyOf(tasks);
            rewards = List.copyOf(rewards);
            description = List.copyOf(description);
        }
    }

    /** A place that shows the quest of another chapter again. */
    public record Link(String id, String quest, double x, double y, String shape, double size) {}

    /** @param item like that of a quest */
    public record Task(TaskType type, Name title, String item, long max) {}

    /** @param count 0 if there is nothing to count */
    public record Reward(RewardType type, Name title, String item, long count) {}

    public enum TaskType { ITEM, KILL, GO, GOAL, CHECK, OTHER }

    public enum RewardType { ITEM, XP, LEVELS, RANDOM, CHOICE, OTHER }
}
