package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.http.Support.Fixture;

/**
 * Java reads the option once, when its server is first used. The other tests have used it before
 * and set the option themselves, so this one looks at a Java of its own.
 */
class NoDelayTest {
    @TempDir
    Path dir;

    /** Starts the mod and prints what the server built into Java has read. */
    public static final class Main {
        public static void main(String[] args) throws Exception {
            try (Fixture f = new Fixture(Path.of(args[0]))) {
                Method read = Class.forName("sun.net.httpserver.ServerConfig")
                        .getDeclaredMethod("noDelay");
                read.setAccessible(true);
                System.out.println("noDelay=" + read.invoke(null));
            }
        }
    }

    private String run(String... options) throws Exception {
        List<String> command = new ArrayList<>();
        command.add(Path.of(System.getProperty("java.home"), "bin", "java").toString());
        command.add("--add-opens=jdk.httpserver/sun.net.httpserver=ALL-UNNAMED");
        command.addAll(List.of(options));
        command.addAll(List.of("-cp", System.getProperty("java.class.path"),
                Main.class.getName(), dir.resolve("data").toString()));
        Path output = dir.resolve("output.txt");
        Process process = new ProcessBuilder(command).redirectErrorStream(true)
                .redirectOutput(output.toFile()).start();
        try {
            assertTrue(process.waitFor(60, TimeUnit.SECONDS), "still running");
        } finally {
            process.destroyForcibly();
        }
        String text = Files.readString(output, StandardCharsets.UTF_8);
        assertEquals(0, process.exitValue(), text);
        return text.lines().filter(line -> line.startsWith("noDelay=")).findFirst().orElse(text);
    }

    @Test
    void answersAreSentAtOnce() throws Exception {
        assertEquals("noDelay=true", run());
    }

    @Test
    void theChoiceOfTheServerOwnerStays() throws Exception {
        assertEquals("noDelay=false", run("-Dsun.net.httpserver.nodelay=false"));
    }
}
