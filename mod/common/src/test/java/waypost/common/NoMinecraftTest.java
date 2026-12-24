package waypost.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;

/** This module is shared by every Minecraft version, so it cannot use classes from any of them. */
class NoMinecraftTest {
    private static final Pattern FORBIDDEN = Pattern.compile(
            "\\b(net\\.minecraft|net\\.neoforged|net\\.minecraftforge|net\\.fabricmc|com\\.mojang)\\b");

    @Test
    void sourcesDoNotMentionTheGameOrLoaders() throws IOException {
        List<Path> sources;
        try (Stream<Path> files = Files.walk(Path.of(System.getProperty("waypost.sources")))) {
            sources = files.filter(f -> f.toString().endsWith(".java")).toList();
        }
        assertFalse(sources.isEmpty());
        assertEquals(List.of(), sources.stream().filter(NoMinecraftTest::mentionsGame).toList());
    }

    private static boolean mentionsGame(Path source) {
        try {
            return FORBIDDEN.matcher(Files.readString(source)).find();
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
    }
}
