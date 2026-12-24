package waypost.common;

import java.util.Objects;
import java.util.UUID;

/** A player as shown to other people. The name can change, so compare players by {@code uuid}. */
public record PlayerRef(UUID uuid, String name) {
    public PlayerRef {
        Objects.requireNonNull(uuid, "uuid");
        Objects.requireNonNull(name, "name");
    }
}
