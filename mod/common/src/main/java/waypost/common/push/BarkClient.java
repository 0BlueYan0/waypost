package waypost.common.push;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Proxy;
import java.net.Socket;
import java.net.SocketAddress;
import java.net.SocketTimeoutException;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLParameters;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;

/** Sends one notification to the Bark server of a player. */
public final class BarkClient implements Pusher.Transport {
    public enum Result {
        SENT,
        /** Bark no longer knows the key, or the phone of the key is gone. */
        KEY_GONE,
        /** Sending the same again would not help. */
        REFUSED,
        /** No connection, or a failure that may pass. */
        UNREACHABLE,
        /** No answer in time, which held up a thread all along. */
        TIMED_OUT
    }

    /** Bark hands the message to Apple, which takes 4 KB with what Bark adds. */
    private static final int MAX_BYTES = 3000;
    private static final int MAX_TITLE = 100;
    private static final int MAX_ANSWER = 4096;
    private static final int MAX_ADDRESS = 2048;
    private static final Duration TIMEOUT = Duration.ofSeconds(8);
    /** What follows the key is the example text and options which Bark copies along. */
    private static final Pattern ADDRESS = Pattern.compile(
            "(?i:https)://([^/?#@]+)/([A-Za-z0-9_-]{6,64})(?:[/?#].*)?", Pattern.DOTALL);
    /** Closes the socket of a request that takes too long, which read timeouts alone do not. */
    private static final ScheduledThreadPoolExecutor ALARM = alarm();

    private final Predicate<InetAddress> allowed;
    private final SSLSocketFactory tls;
    private final Duration timeout;

    public BarkClient() {
        this(PublicAddress.guard(PublicAddress::ownAddresses), (SSLSocketFactory) SSLSocketFactory.getDefault(), TIMEOUT);
    }

    /** For tests, which connect to this machine. Nothing in the mod can reach this. */
    BarkClient(Predicate<InetAddress> allowed, SSLSocketFactory tls, Duration timeout) {
        this.allowed = allowed;
        this.tls = tls;
        this.timeout = timeout;
    }

    private static ScheduledThreadPoolExecutor alarm() {
        ScheduledThreadPoolExecutor alarm = new ScheduledThreadPoolExecutor(1, task -> {
            Thread thread = new Thread(task, "waypost-push-timer");
            thread.setDaemon(true);
            return thread;
        });
        alarm.setRemoveOnCancelPolicy(true);
        // Short, so that no thread is left long after the server has stopped.
        alarm.setKeepAliveTime(1, TimeUnit.SECONDS);
        alarm.allowCoreThreadTimeOut(true);
        return alarm;
    }

    /** The address as it is stored, or empty if it is not one of Bark. */
    public static Optional<String> address(String input) {
        String trimmed = input.strip();
        if (trimmed.length() > MAX_ADDRESS) {
            return Optional.empty();
        }
        Matcher match = ADDRESS.matcher(trimmed);
        if (!match.matches()) {
            return Optional.empty();
        }
        try {
            URI server = new URI("https://" + match.group(1));
            if (server.getHost() == null || server.getRawUserInfo() != null
                    || server.getPort() > 65535) {
                return Optional.empty();
            }
        } catch (URISyntaxException e) {
            return Optional.empty();
        }
        return Optional.of("https://" + match.group(1) + "/" + match.group(2));
    }

    /** The message as JSON, with the text cut short if it is too long. */
    static String json(Map<String, String> fields) {
        Map<String, String> cut = new LinkedHashMap<>(fields);
        cut.computeIfPresent("title", (name, title) -> cut(title, MAX_TITLE));
        cut.computeIfPresent("group", (name, group) -> cut(group, MAX_TITLE));
        String json = object(cut);
        String body = cut.get("body");
        if (body == null || bytes(json) <= MAX_BYTES) {
            return json;
        }
        // The longest beginning that fits.
        int low = 0;
        int high = body.codePointCount(0, body.length());
        while (low < high) {
            int middle = (low + high + 1) / 2;
            cut.put("body", cut(body, middle));
            if (bytes(object(cut)) <= MAX_BYTES) {
                low = middle;
            } else {
                high = middle - 1;
            }
        }
        cut.put("body", cut(body, low));
        return object(cut);
    }

    private static String cut(String text, int codePoints) {
        if (text.codePointCount(0, text.length()) <= codePoints) {
            return text;
        }
        return text.substring(0, text.offsetByCodePoints(0, codePoints)) + "…";
    }

    private static String object(Map<String, String> fields) {
        JsonObject json = new JsonObject();
        fields.forEach(json::addProperty);
        return json.toString();
    }

    private static int bytes(String text) {
        return text.getBytes(StandardCharsets.UTF_8).length;
    }

    @Override
    public Result send(String address, Map<String, String> fields) {
        Guard guard = new Guard();
        ScheduledFuture<?> late =
                ALARM.schedule(guard::close, timeout.toMillis(), TimeUnit.MILLISECONDS);
        try {
            // Not the system's proxy, which would connect for us, unchecked.
            HttpsURLConnection connection =
                    (HttpsURLConnection) new URL(address).openConnection(Proxy.NO_PROXY);
            connection.setSSLSocketFactory(guard);
            connection.setInstanceFollowRedirects(false);
            connection.setConnectTimeout((int) timeout.toMillis());
            connection.setReadTimeout((int) timeout.toMillis());
            connection.setRequestMethod("POST");
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
            // A connection that is used again would not be checked again.
            connection.setRequestProperty("Connection", "close");
            byte[] body = json(fields).getBytes(StandardCharsets.UTF_8);
            connection.setDoOutput(true);
            connection.setFixedLengthStreamingMode(body.length);
            try (OutputStream out = connection.getOutputStream()) {
                out.write(body);
            }
            int status = connection.getResponseCode();
            try (InputStream in = status < 400
                    ? connection.getInputStream() : connection.getErrorStream()) {
                return result(status, in == null
                        ? "" : new String(in.readNBytes(MAX_ANSWER), StandardCharsets.UTF_8));
            } finally {
                connection.disconnect();
            }
        } catch (IOException | RuntimeException e) {
            return e instanceof SocketTimeoutException || guard.isClosed()
                    ? Result.TIMED_OUT : Result.UNREACHABLE;
        } finally {
            late.cancel(false);
        }
    }

    private static Result result(int status, String answer) {
        int code = 0;
        String message = "";
        try {
            JsonObject json = JsonParser.parseString(answer).getAsJsonObject();
            code = json.get("code").getAsInt();
            message = json.get("message").getAsString();
        } catch (RuntimeException | StackOverflowError e) {
            // Not the answer of a Bark server.
        }
        if (status == 200 && code == 200) {
            return Result.SENT;
        }
        if (status == 400 && message.contains("device token")) {
            return Result.KEY_GONE;
        }
        if (status == 500 && (message.contains("Unregistered") || message.contains("BadDeviceToken")
                || message.contains("DeviceTokenNotForTopic"))) {
            return Result.KEY_GONE;
        }
        return status >= 500 ? Result.UNREACHABLE : Result.REFUSED;
    }

    /**
     * Gives out the socket of one request, which refuses internal addresses at the moment it
     * connects. Looking the name up first and connecting later could reach another address.
     */
    private final class Guard extends SSLSocketFactory {
        private Socket socket;
        private boolean closed;

        @Override
        public synchronized Socket createSocket() throws IOException {
            if (closed) {
                throw new IOException("The time for a notification is up");
            }
            // A plain new Socket() would go through the SOCKS proxy of the system.
            socket = new Socket(Proxy.NO_PROXY) {
                @Override
                public void connect(SocketAddress endpoint, int millis) throws IOException {
                    if (!(endpoint instanceof InetSocketAddress internet)
                            || !allowed.test(internet.getAddress())) {
                        throw new IOException("Not a public address");
                    }
                    super.connect(endpoint, millis);
                }
            };
            return socket;
        }

        synchronized boolean isClosed() {
            return closed;
        }

        synchronized void close() {
            closed = true;
            if (socket != null) {
                try {
                    socket.close();
                } catch (IOException e) {
                    // It is given up either way.
                }
            }
        }

        /** Puts TLS on the connected socket. */
        @Override
        public Socket createSocket(Socket under, String host, int port, boolean autoClose)
                throws IOException {
            SSLSocket layered = (SSLSocket) tls.createSocket(under, host, port, autoClose);
            // Set here too: the check is left out if another mod replaced the default verifier.
            SSLParameters parameters = layered.getSSLParameters();
            parameters.setEndpointIdentificationAlgorithm("HTTPS");
            layered.setSSLParameters(parameters);
            return layered;
        }

        // The others would connect without the check.
        @Override
        public Socket createSocket(String host, int port) throws IOException {
            throw new IOException("Not checked");
        }

        @Override
        public Socket createSocket(String host, int port, InetAddress local, int localPort)
                throws IOException {
            throw new IOException("Not checked");
        }

        @Override
        public Socket createSocket(InetAddress host, int port) throws IOException {
            throw new IOException("Not checked");
        }

        @Override
        public Socket createSocket(InetAddress host, int port, InetAddress local, int localPort)
                throws IOException {
            throw new IOException("Not checked");
        }

        @Override
        public String[] getDefaultCipherSuites() {
            return tls.getDefaultCipherSuites();
        }

        @Override
        public String[] getSupportedCipherSuites() {
            return tls.getSupportedCipherSuites();
        }
    }
}
