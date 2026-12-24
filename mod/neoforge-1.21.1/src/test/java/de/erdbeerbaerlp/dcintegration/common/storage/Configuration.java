package de.erdbeerbaerlp.dcintegration.common.storage;

public class Configuration {
    public static final Configuration CURRENT = new Configuration();

    public static class Advanced {
        public String chatOutputChannelID = "chat";
    }

    public final Advanced advanced = new Advanced();

    public static Configuration instance() {
        return CURRENT;
    }
}
