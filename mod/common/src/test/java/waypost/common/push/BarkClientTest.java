package waypost.common.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonParser;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Proxy;
import java.net.ProxySelector;
import java.net.Socket;
import java.net.SocketAddress;
import java.net.URI;
import java.net.ServerSocket;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import javax.net.ssl.SSLServerSocket;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;
import waypost.common.push.BarkClient.Result;

class BarkClientTest {
    private static final String KEY = "AbCdEf123456";
    private static final Map<String, String> MESSAGE = Map.of("title", "Sam", "body", "hi");

    @ParameterizedTest
    @CsvSource({
        "https://api.day.app/AbCdEf123456, https://api.day.app/AbCdEf123456",
        "' HTTPS://api.day.app/AbCdEf123456/ ', https://api.day.app/AbCdEf123456",
        "https://api.day.app/AbCdEf123456/推送內容 範例, https://api.day.app/AbCdEf123456",
        "https://api.day.app/AbCdEf123456/Title/Body, https://api.day.app/AbCdEf123456",
        "https://api.day.app/AbCdEf123456?sound=a, https://api.day.app/AbCdEf123456",
        "https://api.day.app/AbCdEf123456#x, https://api.day.app/AbCdEf123456",
        // The first example on the home page of Bark.
        "https://api.day.app/AbCdEf123456/title/body?group=example&ttl=600, https://api.day.app/AbCdEf123456",
        "https://bark.example:8443/a_b-C9/a?url=https://b.example/x, https://bark.example:8443/a_b-C9",
        "https://bark.example:8443/a_b-C9, https://bark.example:8443/a_b-C9",
        "https://[2606:4700::1111]/AbCdEf123456, https://[2606:4700::1111]/AbCdEf123456",
    })
    void addressesAreTidied(String input, String stored) {
        assertEquals(Optional.of(stored), BarkClient.address(input));
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "", "api.day.app/AbCdEf123456", "http://api.day.app/AbCdEf123456",
        "https:///AbCdEf123456", "https://api.day.app", "https://api.day.app/",
        "https://api.day.app/short", "https://api.day.app/has space",
        "https://user@api.day.app/AbCdEf123456", "https://api.day.app?x=/AbCdEf123456",
        "https://api.day.app#/AbCdEf123456", "https://api.day.app/?key=AbCdEf123456",
        "https://api.day.app:99999/AbCdEf123456", "https://bad_host!/AbCdEf123456",
        "https://bark.example/bark/AbCdEf123456",
        "https://api.day.app/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    })
    void otherAddressesAreNotOfBark(String input) {
        assertEquals(Optional.empty(), BarkClient.address(input));
    }

    @Test
    void sendsOneJsonObjectToTheKey() throws IOException {
        try (FakeBark bark = new FakeBark()) {
            assertEquals(Result.SENT, bark.client().send(bark.url(KEY), MESSAGE));
            FakeBark.Request request = bark.requests.get(0);
            assertEquals("/" + KEY, request.path());
            assertEquals("Sam", request.body().get("title").getAsString());
            assertEquals("hi", request.body().get("body").getAsString());
            assertTrue(request.headers().get("content-type").startsWith("application/json"));
        }
    }

    @Test
    void theRealAnswerForAnUnknownKeyMeansThatItIsGone() throws IOException {
        try (FakeBark bark = new FakeBark()) {
            bark.reply(KEY, 400, FakeBark.textOf("/bark/no-such-key.json"));
            assertEquals(Result.KEY_GONE, bark.client().send(bark.url(KEY), MESSAGE));
        }
    }

    @ParameterizedTest
    @CsvSource(delimiter = '|', value = {
        "500 | {\"code\":500,\"message\":\"push failed: Unregistered\"} | KEY_GONE",
        "500 | {\"code\":500,\"message\":\"push failed: BadDeviceToken\"} | KEY_GONE",
        "500 | {\"code\":500,\"message\":\"push failed: DeviceTokenNotForTopic\"} | KEY_GONE",
        "500 | {\"code\":500,\"message\":\"push failed: timeout\"} | UNREACHABLE",
        "503 | <html>busy</html> | UNREACHABLE",
        "400 | {\"code\":400,\"message\":\"bad request\"} | REFUSED",
        "404 | no | REFUSED",
        "200 | {\"code\":500,\"message\":\"x\"} | REFUSED",
        "200 | <html>a portal</html> | REFUSED",
        "201 | {\"code\":200} | REFUSED",
    })
    void answersAreTold(int status, String body, Result result) throws IOException {
        try (FakeBark bark = new FakeBark()) {
            bark.reply(KEY, status, body);
            assertEquals(result, bark.client().send(bark.url(KEY), MESSAGE));
        }
    }

    @Test
    void redirectsAreNotFollowed() throws IOException {
        try (FakeBark bark = new FakeBark()) {
            bark.redirect(KEY, bark.url("elsewhere"));
            assertEquals(Result.REFUSED, bark.client().send(bark.url(KEY), MESSAGE));
            assertEquals(1, bark.requests.size());
        }
    }

    @Test
    void theNameInTheCertificateIsChecked() throws IOException {
        try (FakeBark bark = new FakeBark("dns:other.example")) {
            assertEquals(Result.UNREACHABLE, bark.client().send(bark.url(KEY), MESSAGE));
            assertEquals(0, bark.requests.size());
        }
    }

    /** Another mod can replace the verifier for the whole program. */
    @Test
    void theNameIsCheckedWhateverOtherModsAllow() throws IOException {
        javax.net.ssl.HostnameVerifier before =
                javax.net.ssl.HttpsURLConnection.getDefaultHostnameVerifier();
        javax.net.ssl.HttpsURLConnection.setDefaultHostnameVerifier((host, session) -> true);
        try (FakeBark bark = new FakeBark("dns:other.example")) {
            assertEquals(Result.UNREACHABLE, bark.client().send(bark.url(KEY), MESSAGE));
            assertEquals(0, bark.requests.size());
        } finally {
            javax.net.ssl.HttpsURLConnection.setDefaultHostnameVerifier(before);
        }
    }

    @ParameterizedTest
    @ValueSource(strings = {
        "localhost", "127.0.0.1", "[::1]", "[::ffff:127.0.0.1]", "0.0.0.0", "10.0.0.1",
        "100.64.0.1", "169.254.169.254", "[fd00::1]", "no-such-host.invalid",
    })
    void nothingIsSentToInternalAddresses(String host) throws IOException {
        try (FakeBark bark = new FakeBark()) {
            String url = "https://" + host + ":" + bark.port() + "/" + KEY;
            assertEquals(Result.UNREACHABLE, bark.guarded().send(url, MESSAGE));
            assertEquals(0, bark.requests.size());
        }
    }

    /** As with a name that answers with another address the second time. */
    @Test
    void theAddressIsCheckedAtEveryConnection() throws IOException {
        try (FakeBark bark = new FakeBark()) {
            AtomicInteger checks = new AtomicInteger();
            BarkClient client = new BarkClient(address -> checks.incrementAndGet() == 1,
                    bark.tls().getSocketFactory(), Duration.ofSeconds(5));
            assertEquals(Result.SENT, client.send(bark.url(KEY), MESSAGE));
            assertEquals(Result.UNREACHABLE, client.send(bark.url(KEY), MESSAGE));
            assertEquals(1, bark.requests.size());
        }
    }

    @Test
    void theTimeLimitCoversTheWholeRequest() throws IOException {
        // Takes the connection and never speaks TLS.
        try (ServerSocket silent = new ServerSocket(0, 5, InetAddress.getByName("127.0.0.1"));
                FakeBark bark = new FakeBark()) {
            BarkClient client = new BarkClient(
                    address -> true, bark.tls().getSocketFactory(), Duration.ofMillis(500));
            long start = System.nanoTime();
            assertEquals(Result.TIMED_OUT, client.send(
                    "https://127.0.0.1:" + silent.getLocalPort() + "/" + KEY, MESSAGE));
            assertTrue(Duration.ofNanos(System.nanoTime() - start).toSeconds() < 3);
        }
    }

    /** An answer that never stops coming gets past every read timeout. */
    @Test
    void aTricklingAnswerIsCutOff() throws Exception {
        try (FakeBark bark = new FakeBark();
                SSLServerSocket slow = (SSLServerSocket) bark.tls().getServerSocketFactory()
                        .createServerSocket(0, 5, InetAddress.getByName("127.0.0.1"))) {
            Thread server = new Thread(() -> {
                try (Socket socket = slow.accept()) {
                    socket.getInputStream().read();
                    String answer = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n"
                            + " ".repeat(100);
                    for (byte b : answer.getBytes(StandardCharsets.US_ASCII)) {
                        socket.getOutputStream().write(b);
                        socket.getOutputStream().flush();
                        Thread.sleep(100);
                    }
                } catch (IOException | InterruptedException e) {
                    // The client gave up.
                }
            });
            server.setDaemon(true);
            server.start();
            BarkClient client = new BarkClient(
                    address -> true, bark.tls().getSocketFactory(), Duration.ofMillis(700));
            long start = System.nanoTime();
            assertEquals(Result.TIMED_OUT, client.send(
                    "https://localhost:" + slow.getLocalPort() + "/" + KEY, MESSAGE));
            assertTrue(Duration.ofNanos(System.nanoTime() - start).toSeconds() < 3);
        }
    }

    @Test
    void theProxyOfTheSystemIsNotUsed() throws IOException {
        ProxySelector before = ProxySelector.getDefault();
        try (FakeBark bark = new FakeBark();
                ServerSocket proxy = new ServerSocket(0, 5, InetAddress.getByName("127.0.0.1"))) {
            AtomicInteger asked = new AtomicInteger();
            ProxySelector.setDefault(new ProxySelector() {
                @Override
                public List<Proxy> select(URI uri) {
                    asked.incrementAndGet();
                    return List.of(new Proxy(Proxy.Type.HTTP,
                            new InetSocketAddress("127.0.0.1", proxy.getLocalPort())));
                }

                @Override
                public void connectFailed(URI uri, SocketAddress address, IOException e) {}
            });
            BarkClient client = new BarkClient(
                    address -> true, bark.tls().getSocketFactory(), Duration.ofSeconds(1));
            assertEquals(Result.SENT, client.send(bark.url(KEY), MESSAGE));
            assertEquals(0, asked.get());
        } finally {
            ProxySelector.setDefault(before);
        }
    }

    @Test
    void aLongMessageIsCutBetweenCharacters() {
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("title", "Sam");
        fields.put("body", "😀字\"\n".repeat(2000));
        fields.put("url", "waypost://feed?s=x");
        String json = BarkClient.json(fields);
        int size = json.getBytes(StandardCharsets.UTF_8).length;
        assertTrue(size <= 3000 && size > 2900, "size " + size);
        String body = JsonParser.parseString(json).getAsJsonObject().get("body").getAsString();
        assertTrue(body.endsWith("…"));
        assertTrue(fields.get("body").startsWith(body.substring(0, body.length() - 1)));
        // No half of a surrogate pair.
        assertEquals(body, new String(
                body.getBytes(StandardCharsets.UTF_8), StandardCharsets.UTF_8));
    }
}
