package waypost.neoforge;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** Nothing this mod does may throw into the game. */
final class Safe {
    static final Logger LOG = LoggerFactory.getLogger("Waypost");

    private Safe() {}

    static void run(String what, Runnable action) {
        try {
            action.run();
        } catch (Throwable e) {
            LOG.error("Cannot {}", what, e);
        }
    }

    /** For private messages: an exception message could quote one, so only its type is logged. */
    static void runPrivately(String what, Runnable action) {
        try {
            action.run();
        } catch (Throwable e) {
            LOG.error("Cannot {}: {}", what, e.getClass().getName());
        }
    }
}
