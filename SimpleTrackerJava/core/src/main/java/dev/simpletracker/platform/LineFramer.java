package dev.simpletracker.platform;

import java.util.Timer;
import java.util.TimerTask;
import java.util.function.Consumer;

/**
 * Buffers incoming serial data and emits complete {@code \n}-terminated lines
 * immediately, flushing any trailing partial data after a short idle timeout
 * (device responses may not include a trailing newline).
 *
 * <p>Ported from {@code _forwardData}/{@code _flushLineBuffer} in
 * {@code lib/services/serial_transport.dart}. The flush timer runs on its own
 * daemon thread; {@code onLine} is always invoked synchronously from the caller
 * or, for flushes, from the timer thread.
 */
public final class LineFramer {

    private static final long FLUSH_DELAY_MILLIS = 50;

    private final Consumer<String> onLine;
    private final Timer timer = new Timer("line-framer", true);
    private final StringBuilder buffer = new StringBuilder();
    private TimerTask pendingFlush;

    public LineFramer(Consumer<String> onLine) {
        this.onLine = onLine;
    }

    /** Feed raw decoded text into the framer. */
    public synchronized void feed(String data) {
        if (data == null || data.isEmpty()) {
            return;
        }
        if (pendingFlush != null) {
            pendingFlush.cancel();
            pendingFlush = null;
        }
        buffer.append(data);
        int start = 0;
        int nlIndex;
        while ((nlIndex = buffer.indexOf("\n", start)) != -1) {
            String line = buffer.substring(start, nlIndex);
            if (!line.isEmpty()) {
                onLine.accept(line);
            }
            start = nlIndex + 1;
        }
        // Keep any remaining partial data in the buffer.
        buffer.delete(0, start);
        if (buffer.length() > 0) {
            pendingFlush = new TimerTask() {
                @Override
                public void run() {
                    flush();
                }
            };
            timer.schedule(pendingFlush, FLUSH_DELAY_MILLIS);
        }
    }

    private synchronized void flush() {
        pendingFlush = null;
        String remaining = buffer.toString().trim();
        buffer.setLength(0);
        if (!remaining.isEmpty()) {
            onLine.accept(remaining);
        }
    }

    /** Cancel the flush timer and clear any buffered partial data. */
    public synchronized void reset() {
        if (pendingFlush != null) {
            pendingFlush.cancel();
            pendingFlush = null;
        }
        buffer.setLength(0);
    }

    public void dispose() {
        reset();
        timer.cancel();
    }
}