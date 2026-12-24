package waypost.neoforge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;

import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

class DeviceQueueTest {
    @Test
    void worksInOrderAwayFromTheCallerAndRepliesOnTheGameThread() throws Exception {
        LinkedBlockingQueue<Runnable> gameThread = new LinkedBlockingQueue<>();
        List<String> done = new CopyOnWriteArrayList<>();
        List<Thread> workers = new CopyOnWriteArrayList<>();
        CountDownLatch slow = new CountDownLatch(1);
        try (DeviceQueue queue = new DeviceQueue(gameThread::add)) {
            queue.submit(() -> {
                try {
                    slow.await();
                } catch (InterruptedException e) {
                    throw new AssertionError(e);
                }
                workers.add(Thread.currentThread());
                return "first";
            }, done::add);
            // Returns although the first piece of work has not finished.
            queue.submit(() -> "second", done::add);
            slow.countDown();

            gameThread.poll(5, TimeUnit.SECONDS).run();
            gameThread.poll(5, TimeUnit.SECONDS).run();
        }

        assertEquals(List.of("first", "second"), done);
        assertNotEquals(Thread.currentThread(), workers.get(0));
    }

    @Test
    void closingFinishesTheWorkAndFailuresDoNotStopTheQueue() {
        List<String> done = new CopyOnWriteArrayList<>();
        DeviceQueue queue = new DeviceQueue(Runnable::run);
        queue.<String>submit(() -> {
            throw new IllegalStateException("boom");
        }, done::add);
        queue.submit(() -> "after", done::add);
        queue.close();
        queue.submit(() -> "late", done::add);

        assertEquals(List.of("after"), done);
    }
}
