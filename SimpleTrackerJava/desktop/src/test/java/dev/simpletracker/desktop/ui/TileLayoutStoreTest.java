package dev.simpletracker.desktop.ui;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

class TileLayoutStoreTest {

    @TempDir
    Path tempDir;

    @Test
    void roundTripsThroughDisk() {
        Path file = tempDir.resolve("layout.properties");
        TileLayoutStore store = new TileLayoutStore(file);

        TileLayout layout = new TileLayout(4, List.of(
                new TileLayout.Placement("fix", 0, 0, 2, 1),
                new TileLayout.Placement("rssi", 2, 1, 1, 2)));
        store.save(layout);
        assertEquals(layout, store.loadOrDefault());
    }

    @Test
    void missingFileYieldsDefaultLayout() {
        TileLayoutStore store = new TileLayoutStore(tempDir.resolve("absent.properties"));
        assertEquals(TileLayout.defaultLayout(), store.loadOrDefault());
    }

    @Test
    void malformedContentYieldsDefaultLayout() {
        Path file = tempDir.resolve("bad.properties");
        TileLayoutStore store = new TileLayoutStore(file);
        try {
            Files.writeString(file, "columns=not-a-number\ntile=fix");
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
        assertEquals(TileLayout.defaultLayout(), store.loadOrDefault());
    }

    @Test
    void wellFormedEmptyLayoutIsHonored() {
        // The user is allowed to remove every tile; that state must survive a reload.
        Path file = tempDir.resolve("empty.properties");
        TileLayoutStore store = new TileLayoutStore(file);
        store.save(new TileLayout(5, List.of()));
        TileLayout loaded = store.loadOrDefault();
        assertEquals(5, loaded.columns());
        assertTrue(loaded.placements().isEmpty());
    }

    @Test
    void sanitizeOnLoadDropsUnknownAndOverlappingEntries() {
        Path file = tempDir.resolve("dirty.properties");
        TileLayoutStore store = new TileLayoutStore(file);
        try {
            Files.writeString(file, """
                    columns=5
                    tile=fix,0,0,1,1
                    tile=bogus,4,4,1,1
                    tile=rssi,0,0,1,1
                    """);
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
        TileLayout loaded = store.loadOrDefault();
        assertEquals(5, loaded.columns());
        assertEquals(1, loaded.placements().size());
        assertTrue(loaded.find("fix").isPresent());
        assertTrue(loaded.find("bogus").isEmpty());
        assertTrue(loaded.find("rssi").isEmpty()); // overlapped fix, dropped
    }

    @Test
    void malformedLinesYieldDefaultLayout() {
        Path file = tempDir.resolve("junk.properties");
        TileLayoutStore store = new TileLayoutStore(file);
        try {
            Files.writeString(file, """
                    # comment
                    columns=2
                    not-a-tile-line
                    tile=rssi
                    tile=fix,0,0,1
                    tile=fix,0,0,1,1
                    """);
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
        // "tile=rssi" and the 4-field tile line are malformed -> whole file unusable.
        assertEquals(TileLayout.defaultLayout(), store.loadOrDefault());
    }
}
