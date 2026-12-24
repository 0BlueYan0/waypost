package waypost.neoforge;

import java.lang.reflect.Array;
import java.lang.reflect.Constructor;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.Arrays;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import waypost.common.PlayerRef;

/**
 * Passes public messages from the app to Discord through dcintegration, which only sees what is
 * typed in the game. Reached by reflection, so the mod neither needs it nor breaks without it.
 *
 * <p>It does what dcintegration does with a player's chat: same channel, the player's name and
 * avatar, nothing for players or servers that keep chat off Discord, or for a player without the
 * permission to send chat there. Only public chat may come here.
 */
final class DiscordRelay {
    private static final String PACKAGE = "de.erdbeerbaerlp.dcintegration.common.";

    private final ClassLoader loader;
    private final Executor thread;
    private final Consumer<String> warnings;
    private final Set<String> reported = ConcurrentHashMap.newKeySet();

    /** @param thread one thread of its own, because dcintegration may take its time */
    DiscordRelay(ClassLoader loader, Executor thread, Consumer<String> warnings) {
        this.loader = loader;
        this.thread = thread;
        this.warnings = warnings;
    }

    /**
     * Called on the game thread. An online player's permission is asked right here, because that
     * reads the player. For an offline one a permission mod may go to disk, so it waits its turn on
     * the relay's own thread.
     */
    void publicChat(PlayerRef from, String text, boolean online) {
        Boolean answer = online ? mayChat(from) : null;
        thread.execute(() -> {
            try {
                if (answer != null ? answer : mayChat(from)) {
                    send(from, text);
                }
            } catch (InvocationTargetException e) {
                report("dcintegration failed: " + e.getCause().getClass().getName());
            } catch (ReflectiveOperationException | LinkageError | RuntimeException e) {
                report("This version of dcintegration is not supported: " + e);
            }
        });
    }

    /**
     * The check dcintegration makes before it passes on a player's chat. Where this version has no
     * such check the message goes out, and where the check itself fails it stays, as in the game.
     */
    private boolean mayChat(PlayerRef player) {
        Class<?> integration;
        Object discord;
        try {
            integration = type("DiscordIntegration");
            discord = integration.getField("INSTANCE").get(null);
        } catch (ReflectiveOperationException | LinkageError | RuntimeException e) {
            return true; // send runs into the same and says so
        }
        if (discord == null) {
            return true; // and it says that it is not connected
        }
        try {
            Object server = integration.getMethod("getServerInterface").invoke(discord);
            Class<?> permission = type("util.MinecraftPermission");
            Object wanted = Array.newInstance(permission, 2);
            Array.set(wanted, 0, permission.getField("SEMD_MESSAGES").get(null));
            Array.set(wanted, 1, permission.getField("USER").get(null));
            return (boolean) type("util.McServerInterface")
                    .getMethod("playerHasPermissions", java.util.UUID.class, wanted.getClass())
                    .invoke(server, player.uuid(), wanted);
        } catch (InvocationTargetException e) {
            report("dcintegration failed: " + e.getCause().getClass().getName());
            return false;
        } catch (ReflectiveOperationException | LinkageError | RuntimeException e) {
            report("Cannot ask dcintegration what players may do: " + e);
            return true;
        }
    }

    private void send(PlayerRef from, String text) throws ReflectiveOperationException {
        Class<?> integration = type("DiscordIntegration");
        Object discord = integration.getField("INSTANCE").get(null);
        if (discord == null) {
            report("dcintegration is not connected to Discord");
            return;
        }
        Object texts = type("storage.Localization").getMethod("instance").invoke(null);
        if (((String) field(texts, "discordChatMessage")).isBlank() || hidden(from)) {
            return;
        }
        Object settings = type("storage.Configuration").getMethod("instance").invoke(null);
        String id = (String) field(field(settings, "advanced"), "chatOutputChannelID");
        Object channel = integration.getMethod("getChannel", String.class).invoke(discord, id);
        if (channel == null) {
            report("dcintegration has no chat channel");
            return;
        }
        Class<?> message = type("util.DiscordMessage");
        Constructor<?> create = Arrays.stream(message.getConstructors())
                .filter(c -> c.getParameterCount() == 3
                        && c.getParameterTypes()[1] == String.class
                        && c.getParameterTypes()[2] == boolean.class)
                .findFirst()
                .orElseThrow(() -> new NoSuchMethodException("DiscordMessage"));
        Method send = Arrays.stream(integration.getMethods())
                .filter(m -> m.getName().equals("sendMessage") && m.getParameterCount() == 4
                        && m.getParameterTypes()[2] == message
                        && m.getParameterTypes()[3].isInstance(channel))
                .findFirst()
                .orElseThrow(() -> new NoSuchMethodException("sendMessage"));
        send.invoke(discord, from.name(), from.uuid().toString(),
                create.newInstance(null, quiet(text), true), channel);
    }

    /** Players who linked their account can keep their chat off Discord. */
    private boolean hidden(PlayerRef player) throws ReflectiveOperationException {
        Class<?> links = type("storage.linking.LinkManager");
        if (!(boolean) links.getMethod("isPlayerLinked", java.util.UUID.class)
                .invoke(null, player.uuid())) {
            return false;
        }
        Object link = links.getMethod("getLink", String.class, java.util.UUID.class)
                .invoke(null, null, player.uuid());
        return (boolean) field(field(link, "settings"), "hideFromDiscord");
    }

    /** dcintegration lets chat mention users, which a message from a phone must not. */
    private String quiet(String text) throws ReflectiveOperationException {
        String escaped = text;
        try {
            escaped = (String) type("util.MessageUtils")
                    .getMethod("escapeMarkdown", String.class).invoke(null, text);
        } catch (ClassNotFoundException | NoSuchMethodException e) {
            // Only formatting is at stake.
        }
        return escaped.replace("@everyone", "[at]everyone")
                .replace("@here", "[at]here")
                .replace("<@", "<[at]");
    }

    private Class<?> type(String name) throws ClassNotFoundException {
        return Class.forName(PACKAGE + name, true, loader);
    }

    private static Object field(Object owner, String name) throws ReflectiveOperationException {
        return owner.getClass().getField(name).get(owner);
    }

    private void report(String problem) {
        if (reported.add(problem)) {
            warnings.accept(problem);
        }
    }
}
