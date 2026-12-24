package de.erdbeerbaerlp.dcintegration.common.storage.linking;

import java.util.HashSet;
import java.util.Set;
import java.util.UUID;

public class LinkManager {
    public static final Set<UUID> HIDDEN = new HashSet<>();

    public static class Settings {
        public boolean hideFromDiscord = true;
    }

    public static class Link {
        public final Settings settings = new Settings();
    }

    public static boolean isPlayerLinked(UUID player) {
        return HIDDEN.contains(player);
    }

    public static Link getLink(String discordId, UUID player) {
        return new Link();
    }
}
