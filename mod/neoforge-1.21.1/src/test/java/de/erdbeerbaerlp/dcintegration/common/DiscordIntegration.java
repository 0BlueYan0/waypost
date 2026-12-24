package de.erdbeerbaerlp.dcintegration.common;

import de.erdbeerbaerlp.dcintegration.common.util.DiscordMessage;
import de.erdbeerbaerlp.dcintegration.common.util.McServerInterface;
import de.erdbeerbaerlp.dcintegration.common.util.MinecraftPermission;
import java.util.ArrayList;
import java.util.List;

/** Stands in for the class of the same name in dcintegration 3.0.7. */
public class DiscordIntegration {
    public static DiscordIntegration INSTANCE;

    public static class Channel {}

    public final List<List<String>> sent = new ArrayList<>();
    public Channel channel = new Channel();
    public RuntimeException failure;
    public boolean allowed = true;
    public final List<List<MinecraftPermission>> asked = new ArrayList<>();

    public McServerInterface getServerInterface() {
        return (player, permissions) -> {
            asked.add(List.of(permissions));
            return allowed;
        };
    }

    public Channel getChannel(String id) {
        return "chat".equals(id) ? channel : null;
    }

    public void sendMessage(String name, String uuid, DiscordMessage message, Channel to) {
        if (failure != null) {
            throw failure;
        }
        sent.add(List.of(name, uuid, message.text, String.valueOf(message.isNotRaw)));
    }
}
