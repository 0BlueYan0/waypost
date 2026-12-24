package waypost.neoforge;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * Changes to the paired devices write a file, so the server thread hands them to one thread here.
 * One thread, so that logins are applied in the order they happened.
 */
final class DeviceQueue implements AutoCloseable {
    private final Executor gameThread;
    private final ExecutorService worker = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "waypost-devices");
        thread.setDaemon(true);
        return thread;
    });

    DeviceQueue(Executor gameThread) {
        this.gameThread = gameThread;
    }

    /** Runs {@code work} on the queue's thread and then {@code reply} on the server thread. */
    <T> void submit(Supplier<T> work, Consumer<T> reply) {
        try {
            worker.execute(() -> Safe.run("change the paired devices", () -> {
                T result = work.get();
                gameThread.execute(() -> Safe.run("answer a command", () -> reply.accept(result)));
            }));
        } catch (RejectedExecutionException e) {
            // The server is stopping.
        }
    }

    /** Waits for the work that is still waiting, so a name is not lost at a shutdown. */
    @Override
    public void close() {
        worker.shutdown();
        try {
            if (!worker.awaitTermination(10, TimeUnit.SECONDS)) {
                Safe.LOG.warn("Paired devices are still being saved");
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
