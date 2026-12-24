package waypost.common;

import java.util.Locale;

public enum EventType {
    JOIN, LEAVE, DEATH, ADVANCEMENT, QUEST, CHAT, MSG, SERVER_START, SERVER_STOP;

    private final String wireName = name().toLowerCase(Locale.ROOT);

    /** The value of {@code type} in the protocol. */
    public String wireName() {
        return wireName;
    }

    /** @throws IllegalArgumentException if this version does not know the type */
    public static EventType fromWireName(String wireName) {
        for (EventType type : values()) {
            if (type.wireName.equals(wireName)) {
                return type;
            }
        }
        throw new IllegalArgumentException("unknown event type: " + wireName);
    }
}
