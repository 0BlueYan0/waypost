package waypost.common.push;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.sun.net.httpserver.HttpsConfigurator;
import com.sun.net.httpserver.HttpsServer;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.KeyManagerFactory;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManagerFactory;

/** A Bark server on this machine with a certificate of its own, made by the JDK for each run. */
public final class FakeBark implements Closeable {
    public static final String OK = "{\"code\":200,\"message\":\"success\",\"timestamp\":1}";

    /** @param path as received, which holds the key */
    public record Request(String path, Map<String, String> headers, String text) {
        public JsonObject body() {
            return JsonParser.parseString(text).getAsJsonObject();
        }
    }

    record Reply(int status, String body, Map<String, String> headers) {}

    public final List<Request> requests = new CopyOnWriteArrayList<>();
    private final Map<String, Reply> replies = new ConcurrentHashMap<>();
    private final HttpsServer server;
    private final ExecutorService threads = Executors.newCachedThreadPool();
    private final SSLContext tls;
    /** Holds every answer until it is counted down. */
    public volatile CountDownLatch hold;

    public FakeBark() throws IOException {
        this("dns:localhost,ip:127.0.0.1");
    }

    /** With a certificate for other names, to see that they are checked. */
    FakeBark(String names) throws IOException {
        tls = context(names);
        server = HttpsServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.setHttpsConfigurator(new HttpsConfigurator(tls));
        server.setExecutor(threads);
        server.createContext("/", exchange -> {
            String path = exchange.getRequestURI().getRawPath();
            byte[] body = exchange.getRequestBody().readAllBytes();
            Map<String, String> headers = new ConcurrentHashMap<>();
            exchange.getRequestHeaders().forEach(
                    (name, values) -> headers.put(name.toLowerCase(java.util.Locale.ROOT), values.get(0)));
            requests.add(new Request(path, headers, new String(body, StandardCharsets.UTF_8)));
            CountDownLatch wait = hold;
            if (wait != null) {
                try {
                    wait.await(30, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            Reply reply = replies.getOrDefault(path, new Reply(200, OK, Map.of()));
            reply.headers().forEach(exchange.getResponseHeaders()::set);
            byte[] answer = reply.body().getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(reply.status(), answer.length == 0 ? -1 : answer.length);
            exchange.getResponseBody().write(answer);
            exchange.close();
        });
        server.start();
    }

    public void reply(String key, int status, String body) {
        replies.put("/" + key, new Reply(status, body, Map.of()));
    }

    void redirect(String key, String to) {
        replies.put("/" + key, new Reply(307, "", Map.of("Location", to)));
    }

    public int port() {
        return server.getAddress().getPort();
    }

    public String url(String key) {
        return "https://localhost:" + port() + "/" + key;
    }

    /** A client that may connect to this machine and trusts this certificate. */
    public BarkClient client() {
        return new BarkClient(address -> true, tls.getSocketFactory(), Duration.ofSeconds(5));
    }

    /** As {@link #client}, but with the address check of the mod. */
    BarkClient guarded() {
        return new BarkClient(PublicAddress.guard(PublicAddress::ownAddresses),
                tls.getSocketFactory(), Duration.ofSeconds(5));
    }

    SSLContext tls() {
        return tls;
    }

    public static String textOf(String resource) throws IOException {
        try (InputStream in = FakeBark.class.getResourceAsStream(resource)) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    private static SSLContext context(String names) throws IOException {
        Path folder = Files.createTempDirectory("fake-bark");
        Path store = folder.resolve("key.p12");
        char[] password = "changeit".toCharArray();
        try {
            Process keytool = new ProcessBuilder(
                    Path.of(System.getProperty("java.home"), "bin", "keytool").toString(),
                    "-genkeypair", "-keyalg", "EC", "-alias", "fake", "-dname", "CN=Fake Bark",
                    "-ext", "SAN=" + names, "-validity", "2", "-storetype", "PKCS12",
                    "-keystore", store.toString(), "-storepass", new String(password))
                    .redirectErrorStream(true)
                    .start();
            String output = new String(keytool.getInputStream().readAllBytes());
            if (keytool.waitFor() != 0) {
                throw new IOException(output);
            }
            KeyStore keys = KeyStore.getInstance(store.toFile(), password);
            KeyManagerFactory mine = KeyManagerFactory.getInstance(
                    KeyManagerFactory.getDefaultAlgorithm());
            mine.init(keys, password);
            KeyStore trusted = KeyStore.getInstance("PKCS12");
            trusted.load(null, null);
            trusted.setCertificateEntry("fake", keys.getCertificate("fake"));
            TrustManagerFactory theirs = TrustManagerFactory.getInstance(
                    TrustManagerFactory.getDefaultAlgorithm());
            theirs.init(trusted);
            SSLContext context = SSLContext.getInstance("TLS");
            context.init(mine.getKeyManagers(), theirs.getTrustManagers(), null);
            return context;
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        } catch (InterruptedException e) {
            throw new UncheckedIOException(new IOException(e));
        } finally {
            Files.deleteIfExists(store);
            Files.delete(folder);
        }
    }

    @Override
    public void close() {
        CountDownLatch wait = hold;
        if (wait != null) {
            wait.countDown();
        }
        server.stop(0);
        threads.shutdownNow();
    }
}
