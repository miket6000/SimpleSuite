package dev.simpletracker.logic;

import java.util.ArrayDeque;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.Consumer;

/**
 * Serialises command sends and matches each incoming response to the command
 * at the head of the queue. Ported from {@code lib/logic/serial_command_queue.dart}.
 *
 * <p>Thread-safety: {@code enqueue}/{@code handleIncomingResponse}/{@code failAll}
 * may be called from any thread. Sends are strictly one-at-a-time; only the head
 * command's future is completed by an incoming response.
 */
public final class SerialCommandQueue {

    public static final long DEFAULT_TIMEOUT_MILLIS = 5000;

    private final Consumer<String> sendCommand;
    private final long timeoutMillis;
    private final ScheduledExecutorService scheduler;
    private final ArrayDeque<QueuedCommand> queue = new ArrayDeque<>();
    private boolean sending;
    private volatile String currentCommand;

    public SerialCommandQueue(Consumer<String> sendCommand) {
        this(sendCommand, DEFAULT_TIMEOUT_MILLIS, null);
    }

    public SerialCommandQueue(Consumer<String> sendCommand, long timeoutMillis,
                              ScheduledExecutorService scheduler) {
        this.sendCommand = sendCommand;
        this.timeoutMillis = timeoutMillis;
        this.scheduler = scheduler != null ? scheduler : SharedScheduler.instance();
    }

    public String currentCommand() {
        return currentCommand;
    }

    /**
     * Queue a serial send. If {@code expectResponse} is true, the returned future
     * completes with the response line handled by {@link #handleIncomingResponse},
     * or exceptionally on timeout / send failure.
     */
    public CompletableFuture<String> enqueue(String command, boolean expectResponse) {
        CompletableFuture<String> future = new CompletableFuture<>();
        synchronized (this) {
            queue.addLast(new QueuedCommand(command, future, expectResponse));
        }
        processQueue();
        return future;
    }

    /**
     * @return the command this response completed, or null if the queue was idle
     */
    public String handleIncomingResponse(String response) {
        QueuedCommand current;
        synchronized (this) {
            if (queue.isEmpty()) {
                return null;
            }
            current = queue.getFirst();
            cancelTimer(current);
            queue.removeFirst();
            sending = false;
        }
        if (!current.future.isDone()) {
            current.future.complete(response);
        }
        processQueue();
        return current.command;
    }

    /** Fail and clear all pending queued commands (used when serial dies). */
    public void failAll(String reason) {
        synchronized (this) {
            for (QueuedCommand q : queue) {
                cancelTimer(q);
                if (!q.future.isDone()) {
                    q.future.completeExceptionally(new IllegalStateException(reason));
                }
            }
            queue.clear();
            sending = false;
            currentCommand = null;
        }
    }

    private void cancelTimer(QueuedCommand q) {
        if (q.timer != null) {
            q.timer.cancel(false);
            q.timer = null;
        }
    }

    private void processQueue() {
        QueuedCommand current;
        synchronized (this) {
            if (sending || queue.isEmpty()) {
                return;
            }
            current = queue.getFirst();
            currentCommand = current.command;
            sending = true;
        }

        // Fire-and-forget path: command does not expect a response.
        if (!current.expectResponse) {
            try {
                sendCommand.accept(current.command);
                if (!current.future.isDone()) {
                    current.future.complete("");
                }
            } catch (Throwable t) {
                if (!current.future.isDone()) {
                    current.future.completeExceptionally(t);
                }
            } finally {
                synchronized (this) {
                    queue.removeFirst();
                    sending = false;
                }
                processQueue();
            }
            return;
        }

        current.timer = scheduler.schedule(() -> onTimeout(current),
                timeoutMillis, TimeUnit.MILLISECONDS);
        try {
            sendCommand.accept(current.command);
        } catch (Throwable t) {
            cancelTimer(current);
            synchronized (this) {
                if (!queue.isEmpty() && queue.getFirst() == current) {
                    queue.removeFirst();
                }
                sending = false;
            }
            if (!current.future.isDone()) {
                current.future.completeExceptionally(t);
            }
            processQueue();
        }
    }

    private void onTimeout(QueuedCommand current) {
        synchronized (this) {
            if (queue.isEmpty() || queue.getFirst() != current) {
                return; // already completed or removed
            }
            queue.removeFirst();
            sending = false;
        }
        if (!current.future.isDone()) {
            current.future.completeExceptionally(
                    new TimeoutException("Timeout waiting for: " + current.command));
        }
        processQueue();
    }

    private static final class QueuedCommand {
        final String command;
        final CompletableFuture<String> future;
        final boolean expectResponse;
        ScheduledFuture<?> timer;

        QueuedCommand(String command, CompletableFuture<String> future, boolean expectResponse) {
            this.command = command;
            this.future = future;
            this.expectResponse = expectResponse;
        }
    }

    /** Shared daemon scheduler used when no explicit one is supplied. */
    private static final class SharedScheduler {
        private static final ScheduledExecutorService INSTANCE =
                Executors.newScheduledThreadPool(1, new ThreadFactory() {
                    @Override
                    public Thread newThread(Runnable r) {
                        Thread t = new Thread(r, "serial-queue");
                        t.setDaemon(true);
                        return t;
                    }
                });

        static ScheduledExecutorService instance() {
            return INSTANCE;
        }
    }
}