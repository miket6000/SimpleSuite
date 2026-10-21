package dev.simpletracker.desktop.ui;

import java.io.PrintWriter;
import java.io.StringWriter;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;

/** Appends UI error/diagnostics lines to ~/.simpletracker/logs/ui.log. */
public final class UiErrorLog {

    private static final DateTimeFormatter TS = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss.SSS");

    private UiErrorLog() {
    }

    public static void record(String message, Throwable t) {
        try {
            StringBuilder sb = new StringBuilder();
            sb.append(TS.format(LocalDateTime.now())).append(' ').append(message).append('\n');
            if (t != null) {
                StringWriter sw = new StringWriter();
                t.printStackTrace(new PrintWriter(sw));
                sb.append(sw);
            }
            Path p = Path.of(System.getProperty("user.home"), ".simpletracker", "logs", "ui.log");
            Files.createDirectories(p.getParent());
            Files.writeString(p, sb.toString(), StandardCharsets.UTF_8,
                    Files.exists(p) ? StandardOpenOption.APPEND : StandardOpenOption.CREATE);
        } catch (Exception ignored) {
            // best-effort diagnostics only
        }
    }
}