package waypost.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class WaypostConfigTest {
    private static final WaypostConfig DEFAULTS = new WaypostConfig("", "127.0.0.1", 8765, 30, "http://127.0.0.1:8100");

    @TempDir
    Path dir;

    private WaypostConfig load(String content) throws IOException {
        Path file = dir.resolve("waypost.properties");
        Files.writeString(file, content);
        return WaypostConfig.load(file);
    }

    @Test
    void missingFileIsCreatedWithDefaults() {
        Path file = dir.resolve("config/waypost.properties");
        assertEquals(DEFAULTS, WaypostConfig.load(file));
        assertTrue(Files.exists(file));
        assertEquals(DEFAULTS, WaypostConfig.load(file), "the written file must read back the same");
    }

    @Test
    void readsEveryValue() throws IOException {
        assertEquals(new WaypostConfig("https://map.example", "0.0.0.0", 9000, 7, "https://10.0.0.2/map"), load("""
                public-url = https://map.example/
                bind = 0.0.0.0
                port = 9000
                retention-days = 7
                bluemap-url = https://10.0.0.2/map/
                """));
    }

    @Test
    void existingFileIsNotRewritten() throws IOException {
        String content = "# mine\nport=9000\n";
        load(content);
        assertEquals(content, Files.readString(dir.resolve("waypost.properties")));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "port=abc", "port=0", "port=70000", "bind=",
    })
    void badValuesFallBackToDefaults(String line) throws IOException {
        assertEquals(DEFAULTS, load(line));
    }

    @ParameterizedTest
    @ValueSource(strings = {"bluemap-url=", "bluemap-url =   "})
    void anEmptyBlueMapAddressTurnsTheMapOff(String line) throws IOException {
        assertEquals("", load(line).bluemapUrl());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "127.0.0.1:8100", "ftp://127.0.0.1", "file:///etc", "http://", "not a url",
        "http://user@127.0.0.1", "http://127.0.0.1?x=1", "http://127.0.0.1#x",
        "http://127.0.0.1:99999",
    })
    void anUnusableBlueMapAddressTurnsTheMapOff(String url) throws IOException {
        assertEquals("", load("bluemap-url=" + url).bluemapUrl());
    }

    @ParameterizedTest
    @ValueSource(strings = {"0", "-1", "x", "", "365 days", "99999999999"})
    void unusableRetentionKeepsEverything(String value) throws IOException {
        assertEquals(0, load("retention-days=" + value).retentionDays());
    }

    @ParameterizedTest
    @ValueSource(strings = {"public-url=\\uZZZZ", "retention-days=365\nbind=\\u12"})
    void unreadableContentKeepsEverything(String content) throws IOException {
        assertEquals(new WaypostConfig("", "127.0.0.1", 8765, 0, "http://127.0.0.1:8100"), load(content));
    }

    @Test
    void contentInAnotherEncodingKeepsEverything() throws IOException {
        Path file = dir.resolve("waypost.properties");
        Files.write(file, "# \u4e2d\u6587\nretention-days=365\n".getBytes("Big5"));
        assertEquals(0, WaypostConfig.load(file).retentionDays());
    }

    @Test
    void unreadableFileKeepsEverything() throws IOException {
        Path directory = Files.createDirectory(dir.resolve("waypost.properties"));
        assertEquals(new WaypostConfig("", "127.0.0.1", 8765, 0, "http://127.0.0.1:8100"), WaypostConfig.load(directory));
    }

    @Test
    void byteOrderMarkDoesNotHideTheFirstLine() throws IOException {
        assertEquals(365, load("\uFEFFretention-days=365\n").retentionDays());
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "http://a.example", "a.example", "https://", "https:///x", "not a url",
        "https://user@a.example", "https://a.example?x=1", "https://a.example#x",
        "https://a.example:99999",
    })
    void pairingNeedsAnHttpsAddress(String url) {
        Optional<String> problem = new WaypostConfig(url, "127.0.0.1", 8765, 30, "").pairingProblem();
        assertTrue(problem.orElseThrow().contains("public-url"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"https://a.example", "https://a.example:8443", "HTTPS://a.example"})
    void pairingWorksWithAnHttpsAddress(String url) {
        assertEquals(Optional.empty(), new WaypostConfig(url, "127.0.0.1", 8765, 30, "").pairingProblem());
    }
}
