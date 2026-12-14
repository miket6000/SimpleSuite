package dev.simpletracker.desktop.ui;

import javafx.geometry.Point2D;
import javafx.scene.Node;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyEvent;
import javafx.scene.input.MouseEvent;
import javafx.scene.layout.Region;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Consumer;

/**
 * Editable grid of telemetry tiles. Every grid position is a fixed
 * CELL_W x CELL_H slot plus GAP spacing; tiles occupy colSpan x rowSpan
 * slots and any position may be used or left blank. In edit mode tiles can
 * be dragged to new cells, resized via a bottom-right handle, added from the
 * catalog and removed via their corner button; empty cells show dashed
 * placeholders and the drop rectangle is previewed live.
 */
public final class TileGridView extends Region {

    public static final double CELL_W = 210;
    public static final double CELL_H = 110;
    public static final double GAP = 12;
    public static final double PAD = 16;
    private static final int EDIT_EXTRA_ROWS = 2;

    private TileLayout layout;
    private final Map<String, DataTile> tiles = new LinkedHashMap<>();
    private final List<Placeholder> placeholders = new ArrayList<>();
    private final Region highlight = new Region();
    private boolean editable;
    private Consumer<TileLayout> onLayoutChange;

    // drag-move state
    private DataTile dragTile;
    private double grabX;
    private double grabY;
    private int pendingCol;
    private int pendingRow;
    private boolean pendingValid;

    // resize state
    private DataTile resizeTile;
    private double resizeSceneX;
    private double resizeSceneY;
    private int resizeStartW;
    private int resizeStartH;
    private int pendingW;
    private int pendingH;

    // keyboard-removal selection (last pressed tile in edit mode)
    private DataTile selectedTile;

    private record Placeholder(int col, int row, Region node) {
    }

    public TileGridView(TileLayout initial) {
        this.layout = initial;
        getStyleClass().add("tile-grid");
        highlight.getStyleClass().add("drop-highlight");
        highlight.setMouseTransparent(true);
        highlight.setVisible(false);
        getChildren().add(highlight);

        // Keyboard removal: X / Delete / Backspace removes the selected tile.
        setFocusTraversable(true);
        addEventHandler(KeyEvent.KEY_PRESSED, e -> {
            if (!editable || selectedTile == null) {
                return;
            }
            KeyCode code = e.getCode();
            if (code == KeyCode.X || code == KeyCode.DELETE || code == KeyCode.BACK_SPACE) {
                removeTile(selectedTile.key());
                e.consume();
            }
        });

        rebuild();
    }

    // ------------------------------------------------------------- public API

    public TileLayout tileLayout() {
        return layout;
    }

    /** Notified (on the FX thread) after every committed layout change. */
    public void setOnLayoutChange(Consumer<TileLayout> handler) {
        this.onLayoutChange = handler;
    }

    /** All currently placed tiles (the refresh loop updates these). */
    public Collection<DataTile> placedTiles() {
        return tiles.values();
    }

    public void setEditable(boolean editable) {
        if (this.editable == editable) {
            return;
        }
        cancelGesture();
        this.editable = editable;
        tiles.values().forEach(t -> t.setEditable(editable));
        select(null);
        rebuild();
    }

    public boolean isEditable() {
        return editable;
    }

    /** Place a new tile of the given type at the first free cell. */
    public boolean addTile(TileType type) {
        if (layout.find(type.key()).isPresent()) {
            return false;
        }
        int[] spot = layout.firstFree(1, 1).orElse(new int[]{0, layout.rows()});
        layout.put(type.key(), spot[0], spot[1], 1, 1);
        changed();
        return true;
    }

    /** Replace the whole layout (used by "Reset"); notifies for persistence. */
    public void applyLayout(TileLayout newLayout) {
        cancelGesture();
        this.layout = newLayout;
        changed();
    }

    /** Change the column count; notifies for persistence. */
    public void setColumns(int columns) {
        if (columns == layout.columns()) {
            return;
        }
        layout.setColumns(columns);
        changed();
    }

    // ------------------------------------------------------------- geometry

    private static double x(int col) {
        return PAD + col * (CELL_W + GAP);
    }

    private static double y(int row) {
        return PAD + row * (CELL_H + GAP);
    }

    private static double w(int colSpan) {
        return colSpan * CELL_W + (colSpan - 1) * GAP;
    }

    private static double h(int rowSpan) {
        return rowSpan * CELL_H + (rowSpan - 1) * GAP;
    }

    private int gridRows() {
        return Math.max(1, layout.rows() + (editable ? EDIT_EXTRA_ROWS : 0));
    }

    private int clampCol(double px) {
        int col = (int) Math.floor((px - PAD) / (CELL_W + GAP));
        return Math.max(0, Math.min(col, layout.columns() - 1));
    }

    private int clampRow(double py) {
        int row = (int) Math.floor((py - PAD) / (CELL_H + GAP));
        return Math.max(0, Math.min(row, gridRows() - 1));
    }

    @Override
    protected double computePrefWidth(double height) {
        return PAD * 2 + layout.columns() * CELL_W + (layout.columns() - 1) * GAP;
    }

    @Override
    protected double computePrefHeight(double width) {
        return PAD * 2 + gridRows() * CELL_H + (gridRows() - 1) * GAP;
    }

    // ------------------------------------------------------------- layout

    private void rebuild() {
        highlight.setVisible(false);
        getChildren().clear();
        getChildren().add(highlight);

        Set<String> placedKeys = new HashSet<>();
        for (TileLayout.Placement p : layout.placements()) {
            placedKeys.add(p.key());
            DataTile tile = tiles.computeIfAbsent(p.key(), this::createTile);
            getChildren().add(tile);
        }
        tiles.keySet().retainAll(placedKeys);

        placeholders.clear();
        if (editable) {
            for (int row = 0; row < gridRows(); row++) {
                for (int col = 0; col < layout.columns(); col++) {
                    if (cellCovered(col, row)) {
                        continue;
                    }
                    Region node = new Region();
                    node.getStyleClass().add("grid-cell");
                    node.setMouseTransparent(true);
                    placeholders.add(new Placeholder(col, row, node));
                    getChildren().add(node);
                }
            }
        }
        requestLayout();
    }

    private boolean cellCovered(int col, int row) {
        for (TileLayout.Placement p : layout.placements()) {
            if (col >= p.col() && col < p.col() + p.colSpan()
                    && row >= p.row() && row < p.row() + p.rowSpan()) {
                return true;
            }
        }
        return false;
    }

    private DataTile createTile(String key) {
        DataTile tile = new DataTile(TileType.byKey(key).orElseThrow());
        tile.setOnRemove(() -> removeTile(key));
        attachDragHandlers(tile);
        attachResizeHandlers(tile);
        tile.setEditable(editable);
        return tile;
    }

    @Override
    protected void layoutChildren() {
        for (TileLayout.Placement p : layout.placements()) {
            Node tile = tiles.get(p.key());
            if (tile != null) {
                tile.resizeRelocate(x(p.col()), y(p.row()), w(p.colSpan()), h(p.rowSpan()));
            }
        }
        for (Placeholder ph : placeholders) {
            ph.node().resizeRelocate(x(ph.col()), y(ph.row()), CELL_W, CELL_H);
        }
    }

    // ------------------------------------------------------------- mutations

    private void removeTile(String key) {
        cancelGesture();
        if (selectedTile != null && selectedTile.key().equals(key)) {
            select(null);
        }
        layout.remove(key);
        changed();
    }

    /** Mark the tile for keyboard removal (X / Delete / Backspace). */
    private void select(DataTile tile) {
        if (selectedTile != null) {
            selectedTile.getStyleClass().remove("tile-selected");
        }
        selectedTile = tile;
        if (tile != null) {
            tile.getStyleClass().add("tile-selected");
            requestFocus();
        }
    }

    private void changed() {
        rebuild();
        if (onLayoutChange != null) {
            onLayoutChange.accept(layout);
        }
    }

    private void cancelGesture() {
        if (dragTile != null) {
            dragTile.setOpacity(1);
            dragTile.setTranslateX(0);
            dragTile.setTranslateY(0);
            dragTile = null;
        }
        resizeTile = null;
        pendingValid = false;
        highlight.setVisible(false);
    }

    // ------------------------------------------------------------- drag move

    private void attachDragHandlers(DataTile tile) {
        tile.setOnMousePressed(e -> {
            if (!editable || fromChrome(e)) {
                return;
            }
            dragTile = tile;
            grabX = e.getX();
            grabY = e.getY();
            select(tile);
            tile.setOpacity(0.65);
            tile.toFront();
            e.consume();
        });

        tile.setOnMouseDragged(e -> {
            if (dragTile != tile) {
                return;
            }
            TileLayout.Placement p = layout.find(tile.key()).orElseThrow();
            Point2D inGrid = tile.localToParent(e.getX(), e.getY());
            double tileX = inGrid.getX() - grabX;
            double tileY = inGrid.getY() - grabY;
            tile.setTranslateX(tileX - x(p.col()));
            tile.setTranslateY(tileY - y(p.row()));

            pendingCol = clampCol(tileX);
            pendingRow = clampRow(tileY);
            pendingValid = layout.isFree(pendingCol, pendingRow, p.colSpan(), p.rowSpan(), tile.key());
            showHighlight(pendingCol, pendingRow, p.colSpan(), p.rowSpan(), pendingValid);
            e.consume();
        });

        tile.setOnMouseReleased(e -> {
            if (dragTile != tile) {
                return;
            }
            dragTile = null;
            tile.setOpacity(1);
            tile.setTranslateX(0);
            tile.setTranslateY(0);
            highlight.setVisible(false);
            if (pendingValid) {
                TileLayout.Placement p = layout.find(tile.key()).orElseThrow();
                if (pendingCol != p.col() || pendingRow != p.row()) {
                    layout.put(tile.key(), pendingCol, pendingRow, p.colSpan(), p.rowSpan());
                    changed();
                }
            }
            pendingValid = false;
            e.consume();
        });
    }

    // ------------------------------------------------------------- resize

    private void attachResizeHandlers(DataTile tile) {
        Node handle = tile.resizeHandle();

        handle.setOnMousePressed(e -> {
            if (!editable) {
                return;
            }
            resizeTile = tile;
            TileLayout.Placement p = layout.find(tile.key()).orElseThrow();
            resizeStartW = p.colSpan();
            resizeStartH = p.rowSpan();
            resizeSceneX = e.getSceneX();
            resizeSceneY = e.getSceneY();
            e.consume();
        });

        handle.setOnMouseDragged(e -> {
            if (resizeTile != tile) {
                return;
            }
            TileLayout.Placement p = layout.find(tile.key()).orElseThrow();
            double dx = e.getSceneX() - resizeSceneX;
            double dy = e.getSceneY() - resizeSceneY;
            pendingW = Math.max(1, Math.min(
                    resizeStartW + (int) Math.floor((dx + GAP) / (CELL_W + GAP)),
                    layout.columns() - p.col()));
            pendingH = Math.max(1, Math.min(
                    resizeStartH + (int) Math.floor((dy + GAP) / (CELL_H + GAP)),
                    TileLayout.MAX_COLUMNS));
            pendingValid = layout.isFree(p.col(), p.row(), pendingW, pendingH, tile.key());
            showHighlight(p.col(), p.row(), pendingW, pendingH, pendingValid);
            e.consume();
        });

        handle.setOnMouseReleased(e -> {
            if (resizeTile != tile) {
                return;
            }
            resizeTile = null;
            highlight.setVisible(false);
            if (pendingValid) {
                TileLayout.Placement p = layout.find(tile.key()).orElseThrow();
                if (pendingW != p.colSpan() || pendingH != p.rowSpan()) {
                    layout.put(tile.key(), p.col(), p.row(), pendingW, pendingH);
                    changed();
                }
            }
            pendingValid = false;
            e.consume();
        });
    }

    // ------------------------------------------------------------- helpers

    private void showHighlight(int col, int row, int colSpan, int rowSpan, boolean ok) {
        highlight.getStyleClass().removeAll("drop-ok", "drop-bad");
        highlight.getStyleClass().add(ok ? "drop-ok" : "drop-bad");
        highlight.resizeRelocate(x(col), y(row), w(colSpan), h(rowSpan));
        highlight.setVisible(true);
        highlight.toFront();
    }

    /** True when a mouse event started on this tile's edit chrome (no drag). */
    private boolean fromChrome(MouseEvent e) {
        Node target = e.getPickResult() != null ? e.getPickResult().getIntersectedNode() : null;
        for (Node n = target; n != null; n = n.getParent()) {
            if (n.getStyleClass().contains("tile-remove")
                    || n.getStyleClass().contains("tile-resize-handle")) {
                return true;
            }
        }
        return false;
    }
}
