package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.request;

import io.nayuki.qrcodegen.QrCode;
import java.io.IOException;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.PlayerRef;
import waypost.common.http.Support.Fixture;
import waypost.common.http.Support.Response;

class PairPageTest {
    private static final int QUIET_ZONE = 4;

    @TempDir
    Path dir;

    private Fixture fixture() throws IOException {
        return new Fixture(dir);
    }

    private static Response page(Fixture f, String path, String language) throws IOException {
        return request(f.port, "GET", path,
                language == null ? Map.of() : Map.of("Accept-Language", language), null);
    }

    @Test
    void showsTheCodeWithHeadersThatKeepItPrivate() throws Exception {
        try (Fixture f = fixture()) {
            Response response = page(f, f.pairPath(ALEX), null);
            assertEquals(200, response.status());
            assertEquals("text/html; charset=utf-8", response.headers().get("content-type"));
            assertEquals("no-store", response.headers().get("cache-control"));
            assertEquals("no-referrer", response.headers().get("referrer-policy"));
            assertEquals("nosniff", response.headers().get("x-content-type-options"));
            String csp = response.headers().get("content-security-policy");
            assertTrue(csp.contains("default-src 'none'"), csp);
            assertFalse(csp.contains("script-src"), csp);
            String html = response.body();
            assertTrue(html.contains("Example Server"), html);
            assertTrue(html.contains(">Alex<"), html);
            assertTrue(html.contains("<svg"), html);
            assertTrue(html.contains("width=device-width"), html);
            assertTrue(html.contains("prefers-color-scheme: dark"), html);
            assertFalse(html.contains("<script"), html);
            assertFalse(html.contains("<link"), html);
            assertFalse(html.contains("src="), html);
            Support.codeOn(html);
        }
    }

    @Test
    void theQrCodeCarriesTheAddressAndTheCode() throws Exception {
        String publicUrl = "https://a.example:8443/x";
        try (Fixture f = new Fixture(dir, publicUrl, null)) {
            String html = page(f, f.pairPath(ALEX), null).body();
            String content = "waypost://pair?u=https%3A%2F%2Fa.example%3A8443%2Fx&c="
                    + Support.codeOn(html);
            String query = URI.create(content).getRawQuery();
            assertEquals(publicUrl, URLDecoder.decode(
                    query.substring(2, query.indexOf('&')), StandardCharsets.UTF_8));
            assertQrCode(content, html);
        }
    }

    /** Compares the drawn squares with an encoding of the expected content. */
    private static void assertQrCode(String content, String html) {
        QrCode expected = QrCode.encodeText(content, QrCode.Ecc.MEDIUM);
        int side = expected.size + 2 * QUIET_ZONE;
        assertTrue(html.contains("viewBox=\"0 0 " + side + " " + side + "\""), html);
        assertTrue(html.contains("fill=\"#fff\""), html);
        Set<String> drawn = new HashSet<>();
        Matcher square = Pattern.compile("M(\\d+) (\\d+)h1v1h-1z").matcher(html);
        while (square.find()) {
            drawn.add(square.group(1) + "," + square.group(2));
        }
        Set<String> wanted = new HashSet<>();
        for (int y = 0; y < expected.size; y++) {
            for (int x = 0; x < expected.size; x++) {
                if (expected.getModule(x, y)) {
                    wanted.add((x + QUIET_ZONE) + "," + (y + QUIET_ZONE));
                }
            }
        }
        assertEquals(wanted, drawn);
    }

    @Test
    void chineseForZhAndEnglishOtherwise() throws Exception {
        try (Fixture f = fixture()) {
            String path = f.pairPath(ALEX);
            for (String language : List.of("zh-TW,zh;q=0.9,en;q=0.8", "ZH-Hant", "zh")) {
                assertTrue(page(f, path, language).body().contains("lang=\"zh-Hant\""), language);
            }
            for (String language : new String[] {null, "en-US,zh;q=0.9", "ja"}) {
                assertTrue(page(f, path, language).body().contains("lang=\"en\""), language);
            }
        }
    }

    @Test
    void namesAreEscaped() throws Exception {
        try (Fixture f = fixture()) {
            f.game.serverName = "§6Fun §lServer\n<b>\"A&B\"</b>";
            PlayerRef player = new PlayerRef(UUID.randomUUID(), "<i>'x'&");
            String html = page(f, f.pairPath(player), null).body();
            assertTrue(html.contains("Fun Server &lt;b&gt;&quot;A&amp;B&quot;&lt;/b&gt;"), html);
            assertTrue(html.contains("&lt;i&gt;&#39;x&#39;&amp;"), html);
            assertFalse(html.contains("<i>"), html);
            assertFalse(html.contains("<b>"), html);
            assertFalse(html.contains("§"), html);
        }
    }

    @Test
    void openingThePageDoesNotUseTheCode() throws Exception {
        try (Fixture f = fixture()) {
            String path = f.pairPath(ALEX);
            String code = Support.codeOn(page(f, path, null).body());
            assertEquals(code, Support.codeOn(page(f, path, null).body()));
            assertEquals(200, f.claim(code, "Phone").status());
        }
    }

    @Test
    void usedReplacedExpiredAndUnknownLinksLookTheSame() throws Exception {
        try (Fixture f = fixture()) {
            Response unknown = page(f, "/pair/AAAAAAAAAAAAAAAAAAAAAA", null);
            assertEquals(410, unknown.status());
            assertEquals("text/html; charset=utf-8", unknown.headers().get("content-type"));
            assertEquals("no-store", unknown.headers().get("cache-control"));
            assertEquals("no-referrer", unknown.headers().get("referrer-policy"));
            assertFalse(unknown.body().contains("<svg"), unknown.body());

            String used = f.pairPath(ALEX);
            f.claim(Support.codeOn(page(f, used, null).body()), "Phone");
            String replaced = f.pairPath(ALEX);
            String expired = f.pairPath(ALEX);
            for (String path : List.of(used, replaced)) {
                assertEquals(unknown.body(), page(f, path, null).body());
            }
            f.clock.advance(Duration.ofMinutes(5));
            Response late = page(f, expired, null);
            assertEquals(410, late.status());
            assertEquals(unknown.body(), late.body());
            assertTrue(page(f, expired, "zh").body().contains("lang=\"zh-Hant\""));
        }
    }
}
