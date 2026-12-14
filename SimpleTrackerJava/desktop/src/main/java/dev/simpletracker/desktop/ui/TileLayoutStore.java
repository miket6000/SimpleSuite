package dev.simpletracker.desktop.ui;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

/**
 * Loads/saves the Overview tile layout as a small properties-style file:
 *
 * <pre>
 * columns=3
 * tile=fix,0,0,1,1
 * </pre>
 *
 * Unknown keys, malformed lines and overlaps are resolved by
 * {@link TileLayout#sanitize(int, List)} on load; a missing or unreadable
 * file falls back to the default layout.
 */
public final class TileLayoutStore {

    private final Path file;

    public TileLayoutStore(Path file) {
        this.file = file;
    }

    /** The default store: ~/.simpletracker/overview-layout.properties. */
    public static TileLayoutStore defaultStore() {
        return new TileLayoutStore(Path.of(System.getProperty("user.home"),
                ".simpletracker", "overview-layout.properties"));
    }

    /** Load and sanitize the stored layout, or the default layout on any failure. */
    public TileLayout loadOrDefault() {
        try {
            if (Files.exists(file)) {
                TileLayout parsed = parse(Files.readAllLines(file, StandardCharsets.UTF_8));
                if (parsed != null) {
                    return parsed;
                }
                UiErrorLog.record("tile layout unusable, using default: " + file, null);
            }
        } catch (Exception e) {
            UiErrorLog.record("tile layout load failed (" + file + "): " + e, e);
        }
        return TileLayout.defaultLayout();
    }

    /** Persist the layout; failures are logged and swallowed (best-effort). */
    public void save(TileLayout layout) {
        try {
            Files.createDirectories(file.getParent());
            Files.writeString(file, serialize(layout), StandardCharsets.UTF_8);
        } catch (IOException e) {
            UiErrorLog.record("tile layout save failed (" + file + "): " + e, e);
        }
    }

    // ------------------------------------------------------------- codec

    private static String serialize(TileLayout layout) {
        StringBuilder sb = new StringBuilder();
        sb.append("# SimpleTracker overview tile layout\n");
        sb.append("columns=").append(layout.columns()).append('\n');
        for (TileLayout.Placement p : layout.placements()) {
            sb.append("tile=").append(p.key()).append(',')
                    .append(p.col()).append(',').append(p.row()).append(',')
                    .append(p.colSpan()).append(',').append(p.rowSpan()).append('\n');
        }
        return sb.toString();
    }

    /**
     * Parse the file contents; returns null when anything is malformed (the
     * caller then falls back to the default layout). A well-formed file with
     * no tile lines is a legitimate empty layout and is honored.
     */
    private static TileLayout parse(List<String> lines) {
        Integer columns = null;
        List<TileLayout.Placement> raw = new ArrayList<>();
        for (String line : lines) {
            String trimmed = line.trim();
            if (trimmed.isEmpty() || trimmed.startsWith("#")) {
                continue;
            }
            if (trimmed.startsWith("columns=")) {
                try {
                    columns = Integer.parseInt(trimmed.substring(8).trim());
                } catch (NumberFormatException e) {
                    return null;
                }
            } else if (trimmed.startsWith("tile=")) {
                String[] parts = trimmed.substring(5).split(",");
                if (parts.length != 5) {
                    return null;
                }
                try {
                    raw.add(new TileLayout.Placement(
                            parts[0].trim(),
                            Integer.parseInt(parts[1].trim()),
                            Integer.parseInt(parts[2].trim()),
                            Integer.parseInt(parts[3].trim()),
                            Integer.parseInt(parts[4].trim())));
                } catch (NumberFormatException e) {
                    return null;
                }
            }
            // Unknown prefixes are ignored (forward compatibility).
        }
        return TileLayout.sanitize(columns != null ? columns : 3, raw);
    }
}
