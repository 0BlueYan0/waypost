package waypost.neoforge;

import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.regex.Pattern;
import waypost.common.PlayerRef;

/**
 * What HTTP threads may know about the game, copied on the server thread.
 *
 * <p>The lists are copied rather than the answers, so that a player who was never seen is answered
 * correctly too.
 *
 * @param bannedUntil when each ban ends, {@link Long#MAX_VALUE} for one that does not
 */
record Snapshot(String serverName, List<PlayerRef> online, Map<UUID, Long> bannedUntil,
        boolean whitelistOn, Set<UUID> whitelisted, Set<UUID> admins) {
    private static final Pattern FORMATTING = Pattern.compile("§.?", Pattern.DOTALL);
    private static final Pattern BLANKS = Pattern.compile("[\\s\\p{Z}\\p{Cc}]+");

    Snapshot {
        online = List.copyOf(online);
        bannedUntil = Map.copyOf(bannedUntil);
        whitelisted = Set.copyOf(whitelisted);
        admins = Set.copyOf(admins);
    }

    /** The same rules as for joining the game, without IP bans: phones have other addresses. */
    boolean isAllowed(UUID player, long now) {
        Long end = bannedUntil.get(player);
        if (end != null && end >= now) {
            return false;
        }
        return !whitelistOn || whitelisted.contains(player) || admins.contains(player);
    }

    /** The message of the day as one line of plain text. */
    static String cleanName(String motd) {
        String name = motd == null ? "" : FORMATTING.matcher(motd).replaceAll("");
        name = BLANKS.matcher(name).replaceAll(" ").trim();
        return name.isEmpty() ? "Minecraft" : name;
    }
}
