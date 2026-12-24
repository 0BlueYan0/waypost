package de.erdbeerbaerlp.dcintegration.common.storage;

public class Localization {
    public static final Localization CURRENT = new Localization();

    public String discordChatMessage = "%player%: %msg%";

    public static Localization instance() {
        return CURRENT;
    }
}
