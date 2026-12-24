package de.erdbeerbaerlp.dcintegration.common.util;

public class DiscordMessage {
    public final String text;
    public final boolean isNotRaw;

    public DiscordMessage(Object embed, String text, boolean isNotRaw) {
        this.text = text;
        this.isNotRaw = isNotRaw;
    }
}
