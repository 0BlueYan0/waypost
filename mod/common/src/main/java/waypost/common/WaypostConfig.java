package waypost.common;

import java.io.IOException;
import java.io.Reader;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Optional;
import java.util.Properties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * @param publicUrl     the address phones use, without a trailing slash; empty until the owner sets it
 * @param retentionDays how long events are kept; 0 keeps them forever
 */
public record WaypostConfig(String publicUrl, String bind, int port, int retentionDays) {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final WaypostConfig DEFAULTS = new WaypostConfig("", "127.0.0.1", 8765, 30);

    private static final String TEMPLATE = """
            # The https:// address phones use to reach this server, for example https://waypost.example.com
            # Pairing does not work until this is set.
            public-url=

            # Where Waypost listens. Keep 127.0.0.1 when a tunnel or reverse proxy runs on this machine.
            bind=127.0.0.1
            port=8765

            # Events and private messages older than this many days are deleted. 0 keeps everything.
            retention-days=30
            """;

    /**
     * Reads the settings, creating the file if it is missing. Never throws: a value that cannot be
     * used is logged and replaced, so a typo does not stop the game server. An unusable
     * {@code retention-days} becomes 0, because deleting too much cannot be undone.
     */
    public static WaypostConfig load(Path file) {
        Properties values = new Properties();
        try {
            if (Files.notExists(file)) {
                if (file.getParent() != null) {
                    Files.createDirectories(file.getParent());
                }
                Files.writeString(file, TEMPLATE);
            }
            try (Reader reader = Files.newBufferedReader(file)) {
                reader.mark(1);
                // Windows editors can add a byte order mark, which would become part of the first key.
                if (reader.read() != 0xFEFF) {
                    reader.reset();
                }
                values.load(reader);
            }
        } catch (IOException | IllegalArgumentException e) {
            LOG.error("Cannot read {}, using the default settings and keeping all events", file, e);
            return new WaypostConfig(DEFAULTS.publicUrl, DEFAULTS.bind, DEFAULTS.port, 0);
        }
        String bind = values.getProperty("bind", DEFAULTS.bind).trim();
        if (bind.isEmpty()) {
            LOG.warn("bind is empty, using {}", DEFAULTS.bind);
            bind = DEFAULTS.bind;
        }
        return new WaypostConfig(
                values.getProperty("public-url", "").trim().replaceAll("/+$", ""),
                bind,
                number(values, "port", 1, 65535, DEFAULTS.port, DEFAULTS.port),
                number(values, "retention-days", 0, 36500, DEFAULTS.retentionDays, 0));
    }

    /** Says what the owner has to change before phones can pair, or nothing if they can. */
    public Optional<String> pairingProblem() {
        return isUsableAddress(publicUrl)
                ? Optional.empty()
                : Optional.of("Set public-url in the Waypost settings to an https:// address");
    }

    private static boolean isUsableAddress(String url) {
        try {
            URI uri = new URI(url);
            return "https".equalsIgnoreCase(uri.getScheme())
                    && uri.getHost() != null
                    && uri.getPort() <= 65535
                    && uri.getRawUserInfo() == null
                    && uri.getRawQuery() == null
                    && uri.getRawFragment() == null;
        } catch (URISyntaxException e) {
            return false;
        }
    }

    private static int number(
            Properties values, String name, int min, int max, int ifMissing, int ifUnusable) {
        String value = values.getProperty(name);
        if (value == null) {
            return ifMissing;
        }
        try {
            int number = Integer.parseInt(value.trim());
            if (number >= min && number <= max) {
                return number;
            }
        } catch (NumberFormatException e) {
            // Reported below together with numbers out of range.
        }
        LOG.warn("{} must be a number from {} to {}, using {}", name, min, max, ifUnusable);
        return ifUnusable;
    }
}
