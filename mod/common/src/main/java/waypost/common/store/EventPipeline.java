package waypost.common.store;

import java.io.Closeable;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.Iterator;
import java.util.function.Consumer;
import java.util.function.UnaryOperator;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import waypost.common.Event;
import waypost.common.EventType;

/** Takes events off the server's main thread and writes them on a thread of its own. */
public final class EventPipeline implements Closeable {
    private static final Logger LOG = LoggerFactory.getLogger("Waypost");
    private static final Duration CLOSE_TIMEOUT = Duration.ofSeconds(5);

    private final UnaryOperator<Event> append;
    private final int capacity;
    private final Consumer<Event> onStored;
    private final Duration closeTimeout;
    private final ArrayDeque<Event> queue = new ArrayDeque<>();
    private final Thread writer;
    private boolean closed;

    public EventPipeline(EventStore store, int capacity, Consumer<Event> onStored) {
        this(store::append, capacity, onStored, CLOSE_TIMEOUT);
    }

    EventPipeline(UnaryOperator<Event> append, int capacity, Consumer<Event> onStored,
            Duration closeTimeout) {
        this.append = append;
        this.capacity = capacity;
        this.onStored = onStored;
        this.closeTimeout = closeTimeout;
        writer = new Thread(this::run, "waypost-events");
        writer.setDaemon(true);
        writer.start();
    }

    /** Never blocks on the disk and never throws. Events offered after {@link #close} are ignored. */
    public void offer(Event event) {
        Event dropped = null;
        synchronized (queue) {
            if (closed) {
                return;
            }
            if (queue.size() >= capacity) {
                dropped = removeOldestExpendable();
                if (dropped == null) {
                    dropped = event;
                }
            }
            if (dropped != event) {
                queue.add(event);
                queue.notifyAll();
            }
        }
        // Outside the lock, and only the type: the text can be a private message.
        if (dropped != null) {
            LOG.warn("Too many events are waiting to be written, dropped one of type {}",
                    dropped.type().wireName());
        }
    }

    /** Chat and private messages are what people would miss, so other events go first. */
    private Event removeOldestExpendable() {
        for (Iterator<Event> waiting = queue.iterator(); waiting.hasNext(); ) {
            Event event = waiting.next();
            if (event.type() != EventType.CHAT && event.type() != EventType.MSG) {
                waiting.remove();
                return event;
            }
        }
        return null;
    }

    private void run() {
        while (true) {
            Event event;
            synchronized (queue) {
                while (queue.isEmpty() && !closed) {
                    try {
                        queue.wait();
                    } catch (InterruptedException e) {
                        // Only close() ends this thread.
                    }
                }
                event = queue.poll();
            }
            if (event == null) {
                return;
            }
            handle(event);
        }
    }

    private void handle(Event event) {
        Event stored;
        try {
            stored = append.apply(event);
        } catch (Throwable e) {
            // Errors too: if this thread ended, nothing would be stored until a restart.
            report("Cannot store an event", event, e);
            return;
        }
        try {
            onStored.accept(stored);
        } catch (Throwable e) {
            report("Cannot pass on a stored event", stored, e);
        }
    }

    private static void report(String problem, Event event, Throwable cause) {
        if (event.type() == EventType.MSG) {
            // An exception message can quote the event, and with it the private message.
            LOG.error("{} of type msg: {}", problem, cause.getClass().getName());
        } else {
            LOG.error("{} of type {}", problem, event.type().wireName(), cause);
        }
    }

    /** Writes what is waiting, but gives up after a few seconds so the game server can stop. */
    @Override
    public void close() {
        synchronized (queue) {
            closed = true;
            queue.notifyAll();
        }
        try {
            writer.join(closeTimeout.toMillis());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        if (writer.isAlive()) {
            int left;
            synchronized (queue) {
                left = queue.size();
            }
            LOG.warn("Stopped waiting for events to be written, {} are still queued", left);
        }
    }
}
