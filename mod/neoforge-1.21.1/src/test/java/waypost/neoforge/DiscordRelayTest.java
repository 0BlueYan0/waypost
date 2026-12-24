package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import de.erdbeerbaerlp.dcintegration.common.DiscordIntegration;
import de.erdbeerbaerlp.dcintegration.common.storage.Configuration;
import de.erdbeerbaerlp.dcintegration.common.storage.Localization;
import de.erdbeerbaerlp.dcintegration.common.storage.linking.LinkManager;
import de.erdbeerbaerlp.dcintegration.common.util.MinecraftPermission;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import waypost.common.PlayerRef;

class DiscordRelayTest {
    private static final PlayerRef ALEX = new PlayerRef(UUID.randomUUID(), "Alex");
    private static final PlayerRef SAM = new PlayerRef(UUID.randomUUID(), "Sam");

    private final List<String> shown = new ArrayList<>();
    private final List<String> warnings = new ArrayList<>();
    private final DiscordRelay relay =
            new DiscordRelay(getClass().getClassLoader(), Runnable::run, warnings::add);
    private final PhoneMessages messages = new PhoneMessages(Runnable::run,
            line -> shown.add("all " + line), (from, to, text) -> shown.add(to.name() + " " + text),
            (from, text) -> relay.publicChat(from, text, false));
    private DiscordIntegration discord;

    @BeforeEach
    void connect() {
        discord = new DiscordIntegration();
        DiscordIntegration.INSTANCE = discord;
        Configuration.CURRENT.advanced.chatOutputChannelID = "chat";
        Localization.CURRENT.discordChatMessage = "%player%: %msg%";
        LinkManager.HIDDEN.clear();
    }

    @Test
    void publicChatGoesToDiscordOnce() {
        messages.broadcastChat(ALEX, "hi");

        assertEquals(List.of("all [手機] Alex: hi"), shown);
        assertEquals(List.of(List.of("Alex", ALEX.uuid().toString(), "hi", "true")), discord.sent);
    }

    @Test
    void privateMessagesNeverGoToDiscord() {
        messages.deliverMsg(ALEX, SAM, "secret");
        MsgRouter router = new MsgRouter(name -> java.util.Optional.of(SAM),
                (from, to, text, source) -> {});
        router.online(ALEX, List.of(SAM), "secret");
        router.offline(ALEX, "Sam", "secret");

        assertEquals(List.of("Sam secret"), shown);
        assertEquals(List.of(), discord.sent);
    }

    @Test
    void doesNotNotifyAnyoneOnDiscord() {
        messages.broadcastChat(ALEX, "@everyone @here <@123> <@&456> <@!789>");

        String sent = discord.sent.get(0).get(2);
        assertEquals("[at]everyone [at]here <[at]123> <[at]&456> <[at]!789>", sent);
    }

    @Test
    void aFailureDoesNotStopTheGameMessageAndIsLoggedOnce() {
        discord.failure = new IllegalStateException("boom");

        messages.broadcastChat(ALEX, "one");
        messages.broadcastChat(ALEX, "two");

        assertEquals(2, shown.size());
        assertEquals(1, warnings.size(), warnings.toString());
    }

    @Test
    void notConnectedIsLoggedOnce() {
        DiscordIntegration.INSTANCE = null;

        messages.broadcastChat(ALEX, "one");
        messages.broadcastChat(ALEX, "two");

        assertEquals(1, warnings.size(), warnings.toString());
    }

    @Test
    void aMissingChannelIsLoggedOnce() {
        Configuration.CURRENT.advanced.chatOutputChannelID = "nothing";

        messages.broadcastChat(ALEX, "one");
        messages.broadcastChat(ALEX, "two");

        assertEquals(List.of(), discord.sent);
        assertEquals(1, warnings.size(), warnings.toString());
    }

    @Test
    void missingClassesAreLoggedOnce() {
        DiscordRelay without = new DiscordRelay(
                new ClassLoader(null) {}, Runnable::run, warnings::add);

        without.publicChat(ALEX, "one", true);
        without.publicChat(ALEX, "two", false);

        assertEquals(1, warnings.size(), warnings.toString());
        assertTrue(discord.sent.isEmpty());
    }

    @Test
    void aPlayerWhoMayNotSendChatIsKeptOffDiscord() {
        discord.allowed = false;

        relay.publicChat(ALEX, "online", true);
        relay.publicChat(ALEX, "offline", false);

        assertEquals(List.of(), discord.sent);
        assertEquals(List.of(MinecraftPermission.SEMD_MESSAGES, MinecraftPermission.USER),
                discord.asked.get(0));
        assertEquals(List.of(), warnings);
    }

    /** An online player is part of the game, an offline one may take a permission mod to disk. */
    @Test
    void asksAboutAnOnlinePlayerAtOnceAndAboutAnOfflineOneOnItsOwnThread() {
        List<Runnable> later = new ArrayList<>();
        DiscordRelay queued =
                new DiscordRelay(getClass().getClassLoader(), later::add, warnings::add);

        queued.publicChat(ALEX, "online", true);
        assertEquals(1, discord.asked.size());
        queued.publicChat(SAM, "offline", false);
        assertEquals(1, discord.asked.size());

        later.forEach(Runnable::run);
        assertEquals(2, discord.asked.size());
        assertEquals(2, discord.sent.size());
    }

    @Test
    void sendsAndLogsOnceWhenThereIsNoWayToAsk() {
        ClassLoader older = new ClassLoader(getClass().getClassLoader()) {
            @Override
            protected Class<?> loadClass(String name, boolean resolve)
                    throws ClassNotFoundException {
                if (name.endsWith(".MinecraftPermission")) {
                    throw new ClassNotFoundException(name);
                }
                return super.loadClass(name, resolve);
            }
        };
        DiscordRelay old = new DiscordRelay(older, Runnable::run, warnings::add);

        old.publicChat(ALEX, "one", true);
        old.publicChat(ALEX, "two", false);

        assertEquals(2, discord.sent.size());
        assertEquals(1, warnings.size(), warnings.toString());
    }

    @Test
    void followsTheSettingsThatKeepChatOffDiscord() {
        Localization.CURRENT.discordChatMessage = "";
        messages.broadcastChat(ALEX, "off");
        Localization.CURRENT.discordChatMessage = "%msg%";
        LinkManager.HIDDEN.add(ALEX.uuid());
        messages.broadcastChat(ALEX, "hidden");

        assertEquals(List.of(), discord.sent);
        assertEquals(List.of(), warnings);
    }
}
