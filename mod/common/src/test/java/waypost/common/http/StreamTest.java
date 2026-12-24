package waypost.common.http;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static waypost.common.http.Support.ALEX;
import static waypost.common.http.Support.KIM;
import static waypost.common.http.Support.SAM;
import static waypost.common.http.Support.await;

import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.stream.LongStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import waypost.common.Event;
import waypost.common.http.Support.Fixture;
import waypost.common.http.Support.Sse;

class StreamTest {
    @TempDir
    Path dir;

    private Fixture fixture() throws IOException {
        return new Fixture(dir);
    }

    private static List<Long> read(Sse stream, long until) throws IOException {
        List<Long> seqs = new ArrayList<>();
        while (seqs.isEmpty() || seqs.get(seqs.size() - 1) < until) {
            Event event = stream.next();
            assertNotNull(event, "the stream ended after " + seqs.size() + " events");
            seqs.add(event.seq());
        }
        return seqs;
    }

    private static List<Long> range(long from, long to) {
        return LongStream.rangeClosed(from, to).boxed().toList();
    }

    private static long streamThreads() {
        return Thread.getAllStackTraces().keySet().stream()
                .filter(t -> t.isAlive() && t.getName().equals("waypost-stream"))
                .count();
    }

    @Test
    void headersAndPings() throws Exception {
        try (Fixture f = fixture()) {
            Sse stream = f.stream(f.pair(ALEX), "");
            assertEquals(200, stream.status);
            assertEquals("text/event-stream; charset=utf-8", stream.headers.get("content-type"));
            assertEquals("no-store", stream.headers.get("cache-control"));
            assertEquals("no", stream.headers.get("x-accel-buffering"));
            assertEquals(": ping", stream.nextLine());
            assertEquals("", stream.nextLine());
            assertEquals(": ping", stream.nextLine());
        }
    }

    @Test
    void storedEventsThenNewOnesWithoutGapsOrRepeats() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (int i = 1; i <= 50; i++) {
                f.record("stored " + i);
            }
            f.awaitEvents(token, 50);
            Thread writer = new Thread(() -> {
                for (int i = 1; i <= 100; i++) {
                    f.record("new " + i);
                }
            });
            writer.start();
            Sse stream = f.stream(token, "?after=2");
            assertEquals(range(3, 150), read(stream, 150));
            writer.join();
            f.record("last");
            assertEquals(List.of(151L), read(stream, 151));
        }
    }

    @Test
    void replaysMoreThanOnePage() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (int i = 1; i <= 1200; i++) {
                f.record("stored " + i);
                if (i % 500 == 0) {
                    awaitSeq(f, token, i);
                }
            }
            awaitSeq(f, token, 1200);
            assertEquals(range(1, 1200), read(f.stream(token, ""), 1200));
        }
    }

    /** New events that the second page also reads, while they wait in the queue of the stream. */
    @Test
    void eventsStoredDuringTheReplayAreSentOnce() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            for (int i = 1; i <= 600; i++) {
                f.record("stored " + i);
            }
            awaitSeq(f, token, 600);
            CountDownLatch sending = new CountDownLatch(1);
            CountDownLatch release = new CountDownLatch(1);
            f.game.beforeSend = () -> {
                sending.countDown();
                try {
                    release.await(20, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            };
            Sse stream = f.stream(token, "");
            assertTrue(sending.await(10, TimeUnit.SECONDS));
            for (int i = 1; i <= 10; i++) {
                f.record("during " + i);
            }
            awaitSeq(f, token, 610);
            release.countDown();
            assertEquals(range(1, 610), read(stream, 610));
            f.record("after");
            assertEquals(List.of(611L), read(stream, 611));
        }
    }

    private static void awaitSeq(Fixture f, String token, long seq) throws InterruptedException {
        await(() -> {
            try {
                List<Event> newest = f.events(token, "?limit=1");
                return !newest.isEmpty() && newest.get(0).seq() >= seq;
            } catch (IOException e) {
                return false;
            }
        });
    }

    @Test
    void privateMessagesOfOthersAreLeftOutOfReplayAndLiveEvents() throws Exception {
        try (Fixture f = fixture()) {
            String kim = f.pair(KIM);
            String alex = f.pair(ALEX);
            f.core.recordMsg(ALEX, SAM, "stored secret", "game");
            f.record("stored public");
            f.awaitEvents(kim, 1);
            Sse stream = f.stream(kim, "");
            Sse own = f.stream(alex, "");
            assertEquals("stored public", stream.next().text());
            f.core.recordMsg(ALEX, SAM, "live secret", "game");
            f.record("live public");
            assertEquals("live public", stream.next().text());
            assertEquals(List.of("stored secret", "stored public", "live secret", "live public"),
                    List.of(own.next().text(), own.next().text(), own.next().text(),
                            own.next().text()));
        }
    }

    @Test
    void revokingDisconnects() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            Sse stream = f.stream(token, "");
            assertEquals(": ping", stream.nextLine());
            f.core.devices().revoke(ALEX.uuid(), f.core.devices().list(ALEX.uuid()).get(0).id());
            f.record("after revoking");
            assertEquals(null, stream.next());
            assertEquals(401, f.stream(token, "").status);
        }
    }

    @Test
    void banningDisconnects() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            Sse stream = f.stream(token, "");
            assertEquals(": ping", stream.nextLine());
            f.game.banned.add(ALEX.uuid());
            f.record("after the ban");
            assertEquals(null, stream.next());
            assertEquals(403, f.stream(token, "").status);
            await(() -> streamThreads() == 0);
        }
    }

    @Test
    void theSixtyFifthStreamIsRefusedAndAClosedOneFreesItsPlace() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            List<Sse> streams = new ArrayList<>();
            for (int i = 0; i < 64; i++) {
                Sse stream = f.stream(token, "");
                assertEquals(200, stream.status);
                streams.add(stream);
            }
            assertEquals(429, f.stream(token, "").status);
            // Ordinary requests have their own threads.
            assertEquals(200, f.get("/api/v1/status", token).status());
            assertEquals(202, f.chat(token, "hi").status());
            streams.get(0).close();
            await(() -> streamThreads() == 63);
            assertEquals(200, f.stream(token, "").status);
            assertEquals(429, f.stream(token, "").status);
        }
    }

    /**
     * A normal close, unlike one with unread data, only shows when the second write fails. Both
     * writes are in the same ping.
     */
    @Test
    void aClosedPhoneFreesItsPlaceAtTheNextPing() throws Exception {
        WaypostServer.Tuning slow = new WaypostServer.Tuning(Clock.systemUTC(),
                Duration.ofSeconds(2), Duration.ofSeconds(3), Duration.ofSeconds(1),
                Duration.ofDays(1), () -> {}, 1000);
        try (Fixture f = new Fixture(dir, Support.PUBLIC_URL, slow)) {
            Sse stream = f.stream(f.pair(ALEX), "");
            for (String expected : List.of(": ping", "", ": ping", "")) {
                assertEquals(expected, stream.nextLine());
            }
            long start = System.nanoTime();
            stream.close();
            await(() -> streamThreads() == 0);
            long took = System.nanoTime() - start;
            assertTrue(took < Duration.ofSeconds(3).toNanos(), Duration.ofNanos(took).toString());
        }
    }

    /**
     * Closing such a stream first reads the body it announced. Many of them, because one alone
     * does not always reach the moment where that read could not be interrupted any more.
     */
    @Test
    void banningDropsStreamsThatAnnouncedABodyAndNeverSendIt() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            List<Socket> sockets = new ArrayList<>();
            try {
                for (int i = 0; i < 64; i++) {
                    Socket socket = Support.connect(f.port);
                    sockets.add(socket);
                    Support.send(socket, "GET /api/v1/stream HTTP/1.1\r\nHost: localhost\r\n"
                            + "Authorization: Bearer " + token
                            + "\r\nContent-Length: 10\r\n\r\n", null);
                }
                await(() -> streamThreads() == 64);
                f.game.banned.add(ALEX.uuid());
                await(() -> streamThreads() == 0);
                f.game.banned.clear();
                assertEquals(200, f.stream(token, "").status);
            } finally {
                for (Socket socket : sockets) {
                    socket.close();
                }
            }
        }
    }

    /** A phone that asks for the stream and then never reads it. */
    private static Socket stalled(int port, String token) throws IOException {
        Socket socket = new Socket();
        socket.setReceiveBufferSize(4096);
        socket.setSoTimeout(15_000);
        socket.connect(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 5_000);
        Support.send(socket, "GET /api/v1/stream HTTP/1.1\r\nHost: localhost\r\n"
                + "Authorization: Bearer " + token + "\r\n\r\n", null);
        return socket;
    }

    @Test
    void aPhoneThatStopsReadingIsDroppedWithoutHoldingUpOthers() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            try (Socket stuck = stalled(f.port, token)) {
                Sse reader = f.stream(token, "");
                await(() -> streamThreads() == 2);
                String big = "x".repeat(20_000);
                long seq = 0;
                // In batches, so that the one that does read never falls far behind.
                for (int batch = 0; batch < 30; batch++) {
                    for (int i = 0; i < 100; i++) {
                        f.record(big);
                    }
                    assertEquals(range(seq + 1, seq + 100), read(reader, seq + 100));
                    seq += 100;
                }
                await(() -> streamThreads() == 1);
            }
        }
    }

    private void stallAWriter(Fixture f) throws Exception {
        String big = "x".repeat(20_000);
        for (int i = 0; i < 600; i++) {
            f.record(big);
        }
        // Once the socket buffers are full the thread sits in the write.
        await(StreamTest::aStreamIsWriting);
        Thread.sleep(300);
        assertTrue(aStreamIsWriting(), "the write did not block");
    }

    private static boolean aStreamIsWriting() {
        return Thread.getAllStackTraces().entrySet().stream()
                .filter(e -> e.getKey().getName().equals("waypost-stream"))
                .flatMap(e -> Arrays.stream(e.getValue()))
                .anyMatch(frame -> frame.getClassName().startsWith("sun.nio.ch.SocketChannel")
                        && frame.getMethodName().equals("write"));
    }

    @Test
    void closingDoesNotWaitForAPhoneThatStopsReading() throws Exception {
        Fixture f = fixture();
        String token = f.pair(ALEX);
        try (Socket stuck = stalled(f.port, token)) {
            await(() -> streamThreads() == 1);
            stallAWriter(f);
            long start = System.nanoTime();
            f.close();
            assertTrue(System.nanoTime() - start < Duration.ofSeconds(8).toNanos());
            await(() -> streamThreads() == 0);
        }
    }

    @Test
    void revokingDropsAPhoneThatStopsReading() throws Exception {
        try (Fixture f = fixture()) {
            String token = f.pair(ALEX);
            try (Socket stuck = stalled(f.port, token)) {
                await(() -> streamThreads() == 1);
                stallAWriter(f);
                f.core.devices()
                        .revoke(ALEX.uuid(), f.core.devices().list(ALEX.uuid()).get(0).id());
                await(() -> streamThreads() == 0);
            }
        }
    }
}
