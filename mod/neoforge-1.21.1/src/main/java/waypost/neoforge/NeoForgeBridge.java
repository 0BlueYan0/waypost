package waypost.neoforge;

import com.mojang.authlib.GameProfile;
import com.mojang.authlib.properties.Property;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import net.minecraft.ChatFormatting;
import net.minecraft.network.chat.Component;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.server.players.PlayerList;
import net.minecraft.server.players.StoredUserEntry;
import net.minecraft.server.players.UserBanListEntry;
import waypost.common.GameBridge;
import waypost.common.PlayerRef;

/** The game as the shared code sees it: reads from a snapshot, actions queued for the server. */
final class NeoForgeBridge implements GameBridge {
    private final MinecraftServer server;
    private final PhoneMessages messages;
    private volatile Snapshot snapshot;
    /** A stopped server runs queued work on the calling thread, which must not touch the game. */
    private volatile boolean closed;

    /** Must be called on the server thread, like {@link #update}. */
    NeoForgeBridge(MinecraftServer server, DiscordRelay discord) {
        this.server = server;
        this.messages = new PhoneMessages(
                task -> {
                    if (!closed) {
                        server.execute(task);
                    }
                },
                line -> server.getPlayerList().broadcastSystemMessage(Component.literal(line), false),
                this::whisper,
                discord == null ? (from, text) -> {} : (from, text) -> discord.publicChat(from,
                        text, server.getPlayerList().getPlayer(from.uuid()) != null));
        update(null);
    }

    /** @param leaving a player who is logging out and still in the list, or {@code null} */
    void update(ServerPlayer leaving) {
        PlayerList players = server.getPlayerList();
        List<PlayerRef> online = players.getPlayers().stream()
                .filter(player -> player != leaving)
                .map(GameText::ref)
                .toList();
        Map<UUID, Long> banned = new HashMap<>();
        for (UserBanListEntry entry : players.getBans().getEntries()) {
            UUID id = id(entry);
            if (id != null) {
                banned.put(id, entry.getExpires() == null
                        ? Long.MAX_VALUE : entry.getExpires().getTime());
            }
        }
        snapshot = new Snapshot(Snapshot.cleanName(server.getMotd()), online, banned,
                players.isUsingWhitelist(), ids(players.getWhiteList().getEntries()),
                ids(players.getOps().getEntries()));
    }

    /**
     * The {@code textures} property of everyone in the game who has one, as the login gave it.
     * Must be called on the server thread.
     */
    Map<UUID, String> textures() {
        Map<UUID, String> textures = new HashMap<>();
        for (ServerPlayer player : server.getPlayerList().getPlayers()) {
            for (Property property : player.getGameProfile().getProperties().get("textures")) {
                // The first one, as the game does, if a mod added more.
                textures.putIfAbsent(player.getUUID(), property.value());
            }
        }
        return textures;
    }

    private static Set<UUID> ids(Collection<? extends StoredUserEntry<GameProfile>> entries) {
        Set<UUID> ids = new HashSet<>();
        for (StoredUserEntry<GameProfile> entry : entries) {
            UUID id = id(entry);
            if (id != null) {
                ids.add(id);
            }
        }
        return ids;
    }

    private static UUID id(StoredUserEntry<GameProfile> entry) {
        GameProfile user = entry.getUser();
        return user == null ? null : user.getId();
    }

    private void whisper(PlayerRef from, PlayerRef to, String text) {
        ServerPlayer player = server.getPlayerList().getPlayer(to.uuid());
        if (player != null) {
            player.sendSystemMessage(Component
                    .translatable("commands.message.display.incoming", from.name(), text)
                    .withStyle(ChatFormatting.GRAY, ChatFormatting.ITALIC));
        }
    }

    void close() {
        closed = true;
    }

    @Override
    public String serverName() {
        return snapshot.serverName();
    }

    @Override
    public List<PlayerRef> onlinePlayers() {
        return snapshot.online();
    }

    @Override
    public boolean isAllowed(UUID player) {
        return snapshot.isAllowed(player, System.currentTimeMillis());
    }

    @Override
    public void broadcastChat(PlayerRef from, String text) {
        messages.broadcastChat(from, text);
    }

    @Override
    public void deliverMsg(PlayerRef from, PlayerRef to, String text) {
        messages.deliverMsg(from, to, text);
    }
}
