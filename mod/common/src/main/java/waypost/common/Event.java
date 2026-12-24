package waypost.common;

import java.util.List;
import java.util.Objects;

/**
 * One line of the timeline. {@code protocol/README.md} says which fields each type has. Missing
 * fields are {@code null}.
 *
 * @param seq  increases with every stored event; 0 until the store assigns it
 * @param time milliseconds since 1970
 * @param args {@code null} when empty, so that there is one way to write "no arguments"
 * @param to   the receiver of a {@link EventType#MSG}
 */
public record Event(long seq, long time, EventType type, PlayerRef player, PlayerRef to,
                    String text, String key, List<String> args, String source) {
    public Event {
        Objects.requireNonNull(type, "type");
        args = args == null || args.isEmpty() ? null : List.copyOf(args);
    }
}
