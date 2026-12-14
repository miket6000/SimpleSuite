package dev.simpletracker.desktop.ui;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Pure model of the Overview tile-grid layout (no JavaFX, unit-testable).
 * A layout is a column count plus a set of non-overlapping placements; any
 * grid position may be used or left blank, and rows grow downwards as
 * needed.
 */
public final class TileLayout {

    public static final int MAX_COLUMNS = 8;

    /** One tile placement: catalog key, grid position and span. */
    public record Placement(String key, int col, int row, int colSpan, int rowSpan) {
    }

    private int columns;
    private final List<Placement> placements;

    public TileLayout(int columns, List<Placement> placements) {
        if (columns < 1 || columns > MAX_COLUMNS) {
            throw new IllegalArgumentException("columns must be 1.." + MAX_COLUMNS + ", got " + columns);
        }
        this.columns = columns;
        this.placements = new ArrayList<>(placements);
    }

    /** The historical 3-column layout with every tile at 1x1. */
    public static TileLayout defaultLayout() {
        List<String> keys = TileType.keysInDefaultOrder();
        List<Placement> ps = new ArrayList<>();
        for (int i = 0; i < keys.size(); i++) {
            ps.add(new Placement(keys.get(i), i % 3, i / 3, 1, 1));
        }
        return new TileLayout(3, ps);
    }

    public int columns() {
        return columns;
    }

    public List<Placement> placements() {
        return Collections.unmodifiableList(placements);
    }

    /** Number of rows occupied (max bottom edge); empty layout -> 0. */
    public int rows() {
        return placements.stream().mapToInt(p -> p.row() + p.rowSpan()).max().orElse(0);
    }

    public Optional<Placement> find(String key) {
        for (Placement p : placements) {
            if (p.key().equals(key)) {
                return Optional.of(p);
            }
        }
        return Optional.empty();
    }

    /**
     * True when the rectangle (col, row, colSpan, rowSpan) lies inside the
     * grid and does not overlap any placement other than {@code ignoreKey}.
     */
    public boolean isFree(int col, int row, int colSpan, int rowSpan, String ignoreKey) {
        if (col < 0 || row < 0 || colSpan < 1 || rowSpan < 1
                || col + colSpan > columns) {
            return false;
        }
        for (Placement p : placements) {
            if (p.key().equals(ignoreKey)) {
                continue;
            }
            if (col < p.col() + p.colSpan() && p.col() < col + colSpan
                    && row < p.row() + p.rowSpan() && p.row() < row + rowSpan) {
                return false;
            }
        }
        return true;
    }

    /**
     * Insert or move a tile so it occupies (col, row, colSpan, rowSpan).
     * Returns false (no change) when the spot is not free.
     */
    public boolean put(String key, int col, int row, int colSpan, int rowSpan) {
        if (!isFree(col, row, colSpan, rowSpan, key)) {
            return false;
        }
        remove(key);
        placements.add(new Placement(key, col, row, colSpan, rowSpan));
        return true;
    }

    public boolean remove(String key) {
        return placements.removeIf(p -> p.key().equals(key));
    }

    /** Row-major scan for the first free w x h rectangle (may use a fresh row). */
    public Optional<int[]> firstFree(int colSpan, int rowSpan) {
        for (int row = 0; row <= rows(); row++) {
            for (int col = 0; col + colSpan <= columns; col++) {
                if (isFree(col, row, colSpan, rowSpan, null)) {
                    return Optional.of(new int[]{col, row});
                }
            }
        }
        return Optional.empty();
    }

    /**
     * Change the column count. Placements that no longer fit are relocated
     * to the first free spot of the same span; if none exists they are
     * dropped (the user can re-add them from the palette).
     */
    public void setColumns(int newColumns) {
        if (newColumns < 1 || newColumns > MAX_COLUMNS || newColumns == columns) {
            return;
        }
        List<Placement> old = new ArrayList<>(placements);
        columns = newColumns;
        placements.clear();
        for (Placement p : old) {
            int colSpan = Math.min(p.colSpan(), columns);
            if (isFree(p.col(), p.row(), colSpan, p.rowSpan(), null)) {
                placements.add(new Placement(p.key(), p.col(), p.row(), colSpan, p.rowSpan()));
                continue;
            }
            int[] spot = firstFree(colSpan, p.rowSpan()).orElse(null);
            if (spot != null) {
                placements.add(new Placement(p.key(), spot[0], spot[1], colSpan, p.rowSpan()));
            }
        }
    }

    /**
     * Coerce arbitrary (e.g. loaded or corrupted) data into a valid layout:
     * unknown keys dropped, coordinates clamped, spans clamped, overlaps
     * resolved first-wins.
     */
    public static TileLayout sanitize(int columns, List<Placement> raw) {
        int cols = Math.max(1, Math.min(MAX_COLUMNS, columns));
        TileLayout out = new TileLayout(cols, new ArrayList<>());
        for (Placement p : raw) {
            if (p == null || TileType.byKey(p.key()).isEmpty()) {
                continue;
            }
            int col = Math.min(Math.max(p.col(), 0), cols - 1);
            int row = Math.max(p.row(), 0);
            int colSpan = Math.max(1, Math.min(p.colSpan(), cols - col));
            int rowSpan = Math.max(1, Math.min(p.rowSpan(), MAX_COLUMNS));
            if (out.isFree(col, row, colSpan, rowSpan, null)) {
                out.placements.add(new Placement(p.key(), col, row, colSpan, rowSpan));
            }
        }
        return out;
    }

    @Override
    public boolean equals(Object o) {
        if (this == o) {
            return true;
        }
        if (!(o instanceof TileLayout that)) {
            return false;
        }
        return columns == that.columns && placements.equals(that.placements);
    }

    @Override
    public int hashCode() {
        return Objects.hash(columns, placements);
    }

    @Override
    public String toString() {
        return "TileLayout{columns=" + columns + ", placements=" + placements + "}";
    }
}
