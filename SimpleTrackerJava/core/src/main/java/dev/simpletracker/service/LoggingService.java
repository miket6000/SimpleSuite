package dev.simpletracker.service;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Structured logging service with severity levels, file persistence, and a
 * fixed-capacity in-memory ring buffer for the terminal UI.
 * Ported from {@code lib/services/logging_service.dart}.
 */
public final class LoggingService {

    public enum LogLevel {
        DEBUG, INFO, SERIAL, WARNING, ERROR
    }

    public record LogEntry(Instant timestamp, LogLevel level, String message) {

        private static final DateTimeFormatter FORMATTER =
                DateTimeFormatter.ofPattern("HH:mm:ss.SSS").withZone(ZoneId.systemDefault());

        @Override
        public String toString() {
            String tag = level.name();
            // Pad to 7 characters right-aligned (matches Dart: padRight(7))
            while (tag.length() < 7) tag += " ";
            return FORMATTER.format(timestamp) + " [" + tag + "] " + message;
        }
    }

    private static final int MAX_BUFFER_SIZE = 2000;

    private final ArrayDeque<LogEntry> buffer = new ArrayDeque<>();
    private Path logFile;
    /** Serialises file writes so concurrent append calls don't interleave. */
    private final ExecutorService fileWriter = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "log-file-writer");
        t.setDaemon(true);
        return t;
    });

    private volatile Runnable onNewEntry;

    public void setOnNewEntry(Runnable onNewEntry) {
        this.onNewEntry = onNewEntry;
    }

    /** Initialize with the given directory. Creates the log file with a timestamp. */
    public void init(Path directory) throws IOException {
        Files.createDirectories(directory);
        String ts = DateTimeFormatter.ofPattern("yyyy-MM-dd_HH-mm-ss").format(Instant.now().atZone(ZoneId.systemDefault()));
        logFile = directory.resolve("tracker_" + ts + ".log");
        Files.createFile(logFile); // no-op if exists
    }

    public List<String> log() {
        synchronized (buffer) {
            return buffer.stream()
                    .map(LogEntry::toString)
                    .toList();
        }
    }

    public Path currentLogPath() {
        return logFile;
    }

    // Convenience methods ----------------------------------------------------------

    public void debug(String message) { appendEntry(LogLevel.DEBUG, message); }
    public void info(String message) { appendEntry(LogLevel.INFO, message); }
    public void serial(String message) { appendEntry(LogLevel.SERIAL, message); }
    public void warning(String message) { appendEntry(LogLevel.WARNING, message); }
    public void error(String message) { appendEntry(LogLevel.ERROR, message); }

    /** Log a state transition. */
    public void state(String from, String to) {
        info("STATE: " + from + " \u2192 " + to);
    }

    /** Legacy compatibility: append a raw string at SERIAL level. */
    public void append(String line) {
        appendEntry(LogLevel.SERIAL, line);
    }

    public void clearLog() {
        synchronized (buffer) {
            buffer.clear();
        }
        if (logFile != null) {
            fileWriter.execute(() -> {
                try {
                    Files.writeString(logFile, "");
                } catch (IOException e) {
                    // ignore
                }
            });
        }
        onNewEntry();
    }

    public void dispose() {
        fileWriter.shutdownNow();
    }

    // Core ---------------------------------------------------------------------------

    private void appendEntry(LogLevel level, String message) {
        LogEntry entry = new LogEntry(Instant.now(), level, message);
        synchronized (buffer) {
            if (buffer.size() >= MAX_BUFFER_SIZE) {
                buffer.removeFirst();
            }
            buffer.add(entry);
        }
        onNewEntry();
        Path file = logFile;
        if (file != null) {
            fileWriter.execute(() -> {
                try {
                    Files.writeString(file, entry.toString() + System.lineSeparator(),
                            java.nio.file.StandardOpenOption.CREATE,
                            java.nio.file.StandardOpenOption.APPEND);
                } catch (IOException e) {
                    System.err.println("Logging error: " + e.getMessage());
                }
            });
        }
    }

    private void onNewEntry() {
        Runnable r = onNewEntry;
        if (r != null) {
            r.run();
        }
    }
}