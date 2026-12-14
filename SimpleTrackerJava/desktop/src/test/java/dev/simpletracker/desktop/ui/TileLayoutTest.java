package dev.simpletracker.desktop.ui;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TileLayoutTest {

    @Test
    void defaultLayoutIsThreeColumnsOfSingleTiles() {
        TileLayout layout = TileLayout.defaultLayout();
        assertEquals(3, layout.columns());
        assertEquals(12, layout.placements().size());
        assertEquals(4, layout.rows());
        // no overlaps
        for (TileLayout.Placement a : layout.placements()) {
            for (TileLayout.Placement b : layout.placements()) {
                if (a != b) {
                    assertFalse(overlaps(a, b), a.key() + " overlaps " + b.key());
                }
            }
        }
    }

    @Test
    void putRejectsOverlapsAndOutOfBounds() {
        TileLayout layout = new TileLayout(3, List.of(new TileLayout.Placement("fix", 0, 0, 1, 1)));
        assertFalse(layout.put("rssi", 0, 0, 1, 1));              // overlap
        assertFalse(layout.put("rssi", 3, 0, 1, 1));              // beyond columns
        assertFalse(layout.put("rssi", -1, 0, 1, 1));             // negative
        assertFalse(layout.put("rssi", 0, 0, 4, 1));              // span wider than grid
        assertTrue(layout.put("rssi", 1, 0, 1, 1));
        assertEquals(2, layout.placements().size());
    }

    @Test
    void putMovesExistingTileInsteadOfDuplicating() {
        TileLayout layout = new TileLayout(3, List.of(new TileLayout.Placement("fix", 0, 0, 1, 1)));
        assertTrue(layout.put("fix", 2, 2, 1, 1));
        assertEquals(1, layout.placements().size());
        assertEquals(2, layout.find("fix").orElseThrow().col());
        assertEquals(2, layout.find("fix").orElseThrow().row());
    }

    @Test
    void isFreeIgnoresTheMover() {
        TileLayout layout = new TileLayout(3, List.of(new TileLayout.Placement("fix", 1, 1, 2, 2)));
        assertTrue(layout.isFree(1, 1, 2, 2, "fix"));
        assertFalse(layout.isFree(1, 1, 2, 2, "rssi"));
        assertFalse(layout.isFree(0, 0, 2, 2, "rssi"));   // partial overlap
        assertFalse(layout.isFree(2, 2, 1, 1, "rssi"));   // touches corner cell of span
        assertTrue(layout.isFree(0, 0, 1, 1, "rssi"));
        assertTrue(layout.isFree(0, 3, 3, 1, "rssi"));    // below the span
    }

    @Test
    void removeWorks() {
        TileLayout layout = TileLayout.defaultLayout();
        assertTrue(layout.remove("rssi"));
        assertTrue(layout.find("rssi").isEmpty());
        assertFalse(layout.remove("rssi"));
        assertEquals(11, layout.placements().size());
    }

    @Test
    void firstFreeScansRowMajorAndCanUseAFreshRow() {
        TileLayout layout = new TileLayout(2, List.of(
                new TileLayout.Placement("fix", 0, 0, 2, 1),
                new TileLayout.Placement("rssi", 0, 1, 1, 1)));
        // row 0 fully covered, row 1 has (1,1) free
        assertArray(layout.firstFree(1, 1), 1, 1);
        // a 2-wide tile no longer fits rows 0-1, lands on a fresh row
        assertArray(layout.firstFree(2, 1), 0, 2);
    }

    @Test
    void setColumnsRelocatesOrDropsMisfits() {
        TileLayout layout = new TileLayout(4, List.of(
                new TileLayout.Placement("fix", 0, 0, 1, 1),
                new TileLayout.Placement("rssi", 3, 0, 1, 1),      // falls off a 2-col grid
                new TileLayout.Placement("altitude", 2, 2, 2, 1))); // span clipped to 2 -> needs fresh row
        layout.setColumns(2);
        assertEquals(2, layout.columns());
        assertTrue(layout.find("fix").isPresent());
        assertEquals(0, layout.find("fix").orElseThrow().col());
        // rssi relocated somewhere free
        TileLayout.Placement rssi = layout.find("rssi").orElseThrow();
        assertTrue(rssi.col() + 1 <= 2);
        // altitude span clipped and moved to a fresh row
        TileLayout.Placement alt = layout.find("altitude").orElseThrow();
        assertEquals(2, alt.colSpan());
        assertTrue(alt.row() >= 1);
        // nothing overlaps
        for (TileLayout.Placement a : layout.placements()) {
            for (TileLayout.Placement b : layout.placements()) {
                if (a != b) {
                    assertFalse(overlaps(a, b));
                }
            }
        }
    }

    @Test
    void constructorRejectsBadColumnCounts() {
        assertThrows(IllegalArgumentException.class, () -> new TileLayout(0, List.of()));
        assertThrows(IllegalArgumentException.class, () -> new TileLayout(9, List.of()));
    }

    @Test
    void sanitizeDropsUnknownKeysAndResolvesOverlaps() {
        TileLayout out = TileLayout.sanitize(99, List.of(
                new TileLayout.Placement("fix", 0, 0, 1, 1),
                new TileLayout.Placement("no_such_tile", 1, 0, 1, 1),
                new TileLayout.Placement("rssi", 0, 0, 1, 1),          // overlaps fix -> dropped
                new TileLayout.Placement("rssi", -5, -5, 0, 0),        // clamped to 0,0 -> still overlaps fix -> dropped
                new TileLayout.Placement("altitude", 12, 1, 50, 50))); // clamped col/span
        assertEquals(8, out.columns()); // MAX_COLUMNS cap
        assertEquals(2, out.placements().size());
        assertTrue(out.find("fix").isPresent());
        TileLayout.Placement alt = out.find("altitude").orElseThrow();
        assertEquals(7, alt.col()); // clamped to columns-1
        assertEquals(1, alt.colSpan()); // span clamped to fit
        assertEquals(8, alt.rowSpan()); // rowSpan capped at MAX_COLUMNS
    }

    private static boolean overlaps(TileLayout.Placement a, TileLayout.Placement b) {
        return a.col() < b.col() + b.colSpan() && b.col() < a.col() + a.colSpan()
                && a.row() < b.row() + b.rowSpan() && b.row() < a.row() + a.rowSpan();
    }

    private static void assertArray(java.util.Optional<int[]> spot, int col, int row) {
        assertTrue(spot.isPresent());
        assertEquals(col, spot.get()[0]);
        assertEquals(row, spot.get()[1]);
    }
}
