package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertFalse;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;

/** Rules about who may call what, which the classes that need Minecraft cannot be run for. */
class SourcesTest {
    private static String source(String name) throws IOException {
        Path sources = Path.of(System.getProperty("waypost.neoforge.sources"));
        return Files.readString(sources.resolve("waypost/neoforge/" + name + ".java"));
    }

    @Test
    void theMsgInterceptorCannotReachDiscord() throws IOException {
        for (String name : new String[] {"MsgInterceptor", "MsgRouter"}) {
            String source = source(name);
            for (String forbidden : new String[] {"DiscordRelay", "broadcastChat", "publicChat"}) {
                assertFalse(source.contains(forbidden), name + " uses " + forbidden);
            }
        }
    }

    @Test
    void messagesFromTheAppAreNotRecordedASecondTime() throws IOException {
        // The shared code records them itself.
        for (String name : new String[] {"NeoForgeBridge", "PhoneMessages"}) {
            String source = source(name);
            assertFalse(source.contains(".record(") || source.contains(".recordMsg("), name);
        }
    }
}
