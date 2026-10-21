package dev.simpletracker.desktop.map;

import javafx.application.Platform;
import javafx.geometry.Point2D;
import javafx.scene.canvas.Canvas;
import javafx.scene.canvas.GraphicsContext;
import javafx.scene.image.Image;
import javafx.scene.input.MouseButton;
import javafx.scene.input.ScrollEvent;
import javafx.scene.layout.Region;
import javafx.scene.paint.Color;
import javafx.scene.text.Font;

import java.io.ByteArrayInputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * Custom slippy-map control (port of {@code flutter_map}) rendered on a
 * JavaFX {@link Canvas}: Web Mercator projection, fractional zoom, drag pan,
 * mouse-wheel zoom and marker overlays. Tiles come from {@link TileCache}.
 */
public final class SlippyMapPane extends Region {

    public static final double TILE_SIZE = 256;
    public static final int MIN_ZOOM = 1;
    public static final int MAX_ZOOM = 19;
    private static final int MAX_LOADED_TILES = 512;
    private static final int MAX_REQUESTED_TILES = 1024;
    private static final long RETRY_BACKOFF_MS = 500;

    public record Marker(String id, double latitude, double longitude,
                         Color color, boolean showLabel, String label) {}

    private final Canvas canvas = new Canvas();
    private final TileCache cache;

    private TileLayer layer = TileLayer.OSM;
    private double zoom = 14.0;
    private double centerX; // world tile X (16.0 == meridian at zoom 4)
    private double centerY; // world tile Y
    private final Map<String, Marker> markers = new HashMap<>();
    /** Last fetch issue time per visible-but-not-loaded tile (backoff gate). */
    private final Map<TileKey, Long> requested = new HashMap<>();
    private final Map<TileKey, Image> loaded = new HashMap<>();

    private Point2D lastDrag;
    private long lastDiag;
    private long lastFetchDiag;

    public SlippyMapPane(TileCache cache) {
        this.cache = cache;
        getChildren().add(canvas);
        setCenter(46.603, 1.888); // default view
        bindHandlers();
        widthProperty().addListener(o -> resize());
        heightProperty().addListener(o -> resize());
    }

    private void bindHandlers() {
        setOnMousePressed(e -> {
            if (e.getButton() == MouseButton.PRIMARY) {
                lastDrag = new Point2D(e.getX(), e.getY());
            }
        });
        setOnMouseDragged(e -> {
            if (lastDrag != null) {
                centerX -= (e.getX() - lastDrag.getX()) / TILE_SIZE;
                centerY -= (e.getY() - lastDrag.getY()) / TILE_SIZE;
                lastDrag = new Point2D(e.getX(), e.getY());
                redraw();
            }
        });
        setOnMouseReleased(e -> lastDrag = null);
        setOnScroll(this::onScroll);
    }

    private void onScroll(ScrollEvent e) {
        double factor = Math.pow(2, e.getDeltaY() / 400.0);
        double newZoom = clampZoom(zoom + Math.log(factor) / Math.log(2));

        double wx = centerX + (e.getX() - getWidth() / 2.0) / TILE_SIZE;
        double wy = centerY + (e.getY() - getHeight() / 2.0) / TILE_SIZE;
        double wxNew = wx * Math.pow(2, newZoom - zoom);
        double wyNew = wy * Math.pow(2, newZoom - zoom);

        zoom = newZoom;
        centerX = wxNew - (e.getX() - getWidth() / 2.0) / TILE_SIZE;
        centerY = wyNew - (e.getY() - getHeight() / 2.0) / TILE_SIZE;
        redraw();
    }

    // --------------------------------------------------------------- public API

    public void setLayer(TileLayer layer) {
        this.layer = layer;
        redraw();
    }

    public TileLayer layer() {
        return layer;
    }

    public double zoom() {
        return zoom;
    }

    public void setZoom(double zoom) {
        zoom = clampZoom(zoom);
        // Keep the same geographic center when zooming (centerX/Y are measured
        // in tile units at the CURRENT zoom, so rescale them).
        double factor = Math.pow(2, zoom - this.zoom);
        centerX *= factor;
        centerY *= factor;
        this.zoom = zoom;
        redraw();
    }

    public void setCenter(double latitude, double longitude) {
        double n = Math.pow(2, zoom);
        centerX = tileXForLon(longitude, n);
        centerY = tileYForLat(latitude, n);
        redraw();
    }

    public double centerLatitude() {
        return latForTileY(centerY, Math.pow(2, zoom));
    }

    public double centerLongitude() {
        return lonForTileX(centerX, Math.pow(2, zoom));
    }

    public void addMarker(Marker marker) {
        markers.put(marker.id(), marker);
        redraw();
    }

    public void removeMarker(String id) {
        markers.remove(id);
        redraw();
    }

    public void clearMarkers() {
        markers.clear();
        redraw();
    }

    public Marker marker(String id) {
        return markers.get(id);
    }

    // --------------------------------------------------------------- projection

    private static double clampZoom(double z) {
        return Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, z));
    }

    private static double tileXForLon(double lon, double nTiles) {
        return (lon + 180.0) / 360.0 * nTiles;
    }

    private static double tileYForLat(double lat, double nTiles) {
        double latRad = Math.toRadians(Math.max(-85.05112878, Math.min(85.05112878, lat)));
        return (1.0 - Math.log(Math.tan(latRad) + 1.0 / Math.cos(latRad)) / Math.PI) / 2.0 * nTiles;
    }

    private static double lonForTileX(double tx, double nTiles) {
        return tx / nTiles * 360.0 - 180.0;
    }

    private static double latForTileY(double ty, double nTiles) {
        return Math.toDegrees(Math.atan(Math.sinh(Math.PI * (1.0 - 2.0 * ty / nTiles))));
    }

    // --------------------------------------------------------------- rendering

    private void resize() {
        canvas.setWidth(Math.max(1, getWidth()));
        canvas.setHeight(Math.max(1, getHeight()));
        redraw();
    }

    private void diag(String msg) {
        long now = System.currentTimeMillis();
        if (now - lastDiag > 2000) {
            lastDiag = now;
            dev.simpletracker.desktop.ui.UiErrorLog.record("map: " + msg, null);
        }
    }

    private void snap() {
        long now = System.currentTimeMillis();
        if (now - lastFetchDiag < 4000) {
            return;
        }
        lastFetchDiag = now;
        try {
            long t0 = System.nanoTime();
            javafx.scene.image.WritableImage snap =
                    canvas.snapshot(new javafx.scene.SnapshotParameters(), null);
            Path dir = Path.of(System.getProperty("user.home"), ".simpletracker", "logs");
            Files.createDirectories(dir);
            Path file = dir.resolve("map-snapshot.bmp");
            try (java.io.OutputStream out = Files.newOutputStream(file)) {
                int w = (int) snap.getWidth();
                int h = (int) snap.getHeight();
                int rowSize = ((w * 3 + 3) / 4) * 4;
                int dataSize = rowSize * h;
                java.io.ByteArrayOutputStream buf = new java.io.ByteArrayOutputStream();
                try (java.io.DataOutputStream d = new java.io.DataOutputStream(buf)) {
                    d.writeByte('B'); d.writeByte('M');
                    d.writeInt(54 + dataSize);
                    d.writeShort(0); d.writeShort(0);
                    d.writeInt(54);
                    d.writeInt(40); d.writeInt(w); d.writeInt(h);
                    d.writeShort(1); d.writeShort(24);
                    d.writeInt(0); d.writeInt(dataSize);
                    d.writeInt(2835); d.writeInt(2835);
                    d.writeInt(0); d.writeInt(0);
                }
                javafx.scene.image.PixelReader pr = snap.getPixelReader();
                byte[] row = new byte[rowSize];
                for (int y = h - 1; y >= 0; y--) {
                    int o = 0;
                    for (int x = 0; x < w; x++) {
                        int c = pr.getArgb(x, y);
                        row[o++] = (byte) (c & 0xFF);
                        row[o++] = (byte) ((c >> 8) & 0xFF);
                        row[o++] = (byte) ((c >> 16) & 0xFF);
                    }
                    out.write(row);
                }
                out.write(buf.toByteArray());
            }
            dev.simpletracker.desktop.ui.UiErrorLog.record("map: snapshot " + (int) snap.getWidth() + "x" + (int) snap.getHeight()
                    + " in " + ((System.nanoTime() - t0) / 1_000_000) + "ms loaded=" + loaded.size()
                    + " req=" + requested.size(), null);
        } catch (Throwable t) {
            dev.simpletracker.desktop.ui.UiErrorLog.record("map: snapshot FAILED " + t, null);
        }
    }

    private void diagFetch(String msg) {
        long now = System.currentTimeMillis();
        if (now - lastFetchDiag > 2000) {
            lastFetchDiag = now;
            dev.simpletracker.desktop.ui.UiErrorLog.record("map-fetch: " + msg, null);
        }
    }

    private void redraw() {
        double width = canvas.getWidth();
        double height = canvas.getHeight();
        if (width <= 0 || height <= 0) {
            diag("redraw SKIP canvas=" + width + "x" + height);
            return;
        }
        diag("redraw canvas=" + (int) width + "x" + (int) height
                + " zoom=" + zoom + " loaded=" + loaded.size() + " req=" + requested.size());
        GraphicsContext ctx = canvas.getGraphicsContext2D();
        ctx.setFill(Color.rgb(18, 20, 22));
        ctx.fillRect(0, 0, width, height);

        int tz = (int) Math.floor(zoom);
        double scale = Math.pow(2, zoom - tz); // fractional-zoom upscale of base tiles

        // A base tile at index (tx, ty) covers fractional world coords
        // [tx*scale, (tx+1)*scale) x [ty*scale, (ty+1)*scale). Screen position
        // of a fractional world coord w is (w - center)*TILE_SIZE + dim/2.
        double halfW = width / (2.0 * TILE_SIZE);
        double halfH = height / (2.0 * TILE_SIZE);
        int t0 = (int) Math.floor((centerX - halfW) / scale);
        int t1 = (int) Math.floor((centerX + halfW) / scale);
        int u0 = (int) Math.floor((centerY - halfH) / scale);
        int u1 = (int) Math.floor((centerY + halfH) / scale);

        Set<TileKey> visible = new HashSet<>();
        int issued = 0;
        for (int ty = u0; ty <= u1; ty++) {
            for (int tx = t0; tx <= t1; tx++) {
                TileKey key = new TileKey(layer, tz, tx, ty);
                visible.add(key);
                double drawX = (tx * scale - centerX) * TILE_SIZE + width / 2.0;
                double drawY = (ty * scale - centerY) * TILE_SIZE + height / 2.0;
                if (drawTile(ctx, key, drawX, drawY, TILE_SIZE * scale)) issued++;
            }
        }
        if (issued > 0) {
            diagFetch("issued " + issued + " fetches layer=" + layer + " tz=" + tz
                    + " first=" + t0 + "," + u0);
        }
        drawMarkers(ctx, width, height);
        prune(visible);
        snap();
    }

    private void prune(Set<TileKey> visible) {
        if (loaded.size() > MAX_LOADED_TILES) {
            loaded.keySet().removeIf(k -> !visible.contains(k));
        }
        if (requested.size() > MAX_REQUESTED_TILES) {
            requested.keySet().removeIf(k -> !visible.contains(k));
        }
    }

    private boolean drawTile(GraphicsContext ctx, TileKey key, double drawX, double drawY, double size) {
        Image image = loaded.get(key);
        if (image == null) {
            // Fall back to any already-loaded layer for the same spot so the map
            // never flashes a dark grid while the active layer's tiles download.
            for (Map.Entry<TileKey, Image> e : loaded.entrySet()) {
                TileKey k = e.getKey();
                if (k.tz() == key.tz() && k.tx() == key.tx() && k.ty() == key.ty()) {
                    image = e.getValue();
                    break;
                }
            }
        }
        if (image != null) {
            ctx.drawImage(image, drawX, drawY, size, size);
        } else {
            ctx.setFill(Color.rgb(28, 32, 36));
            ctx.fillRect(drawX, drawY, size, size);
            ctx.setStroke(Color.rgb(60, 68, 76));
            ctx.strokeRect(drawX, drawY, size, size);
        }

        // Fetch the active layer's tile. A short backoff stops the same tile
        // being re-issued on every redraw (e.g. mid-pan) while failed tiles
        // still cycle quickly.
        long now = System.currentTimeMillis();
        Long lastIssue = requested.get(key);
        if (!loaded.containsKey(key)
                && (lastIssue == null || now - lastIssue > RETRY_BACKOFF_MS)) {
            requested.put(key, now);
            int n = (int) Math.pow(2, key.tz());
            int wrappedX = ((key.tx() % n) + n) % n;
            cache.fetchAsync(key.layer(), key.tz(), wrappedX, key.ty())
                    .thenAccept(bytes -> Platform.runLater(() -> showTile(key, bytes)));
            return true;
        }
        return false;
    }

    private void showTile(TileKey key, byte[] bytes) {
        if (bytes == null || bytes.length == 0) {
            // Keep the issue timestamp: the next redraw re-requests only after
            // RETRY_BACKOFF_MS, which keeps failed tiles cycling without a
            // per-redraw request storm.
            diagFetch("fetch FAILED " + key.layer() + "/" + key.tz() + "/" + key.tx() + "/" + key.ty());
            return;
        }
        Image image = new Image(new ByteArrayInputStream(bytes));
        if (!image.isError()) {
            loaded.put(key, image);
            requested.remove(key);
            redraw();
        } else {
            diagFetch("tile decode ERROR " + key.layer() + "/" + key.tz() + "/" + key.tx() + "/" + key.ty());
        }
    }

    private void drawMarkers(GraphicsContext ctx, double width, double height) {
        double nTiles = Math.pow(2, zoom);
        for (Marker marker : markers.values()) {
            double tx = tileXForLon(marker.longitude(), nTiles);
            double ty = tileYForLat(marker.latitude(), nTiles);
            double x = (tx - centerX) * TILE_SIZE + width / 2.0;
            double y = (ty - centerY) * TILE_SIZE + height / 2.0;

            ctx.setFill(marker.color().deriveColor(0, 1, 1, 0.28));
            ctx.fillOval(x - 15, y - 15, 30, 30);
            ctx.setLineWidth(2.5);
            ctx.setStroke(marker.color());
            ctx.strokeOval(x - 8, y - 8, 16, 16);
            ctx.setFill(marker.color());
            ctx.fillOval(x - 4, y - 4, 8, 8);

            if (marker.showLabel()) {
                ctx.setFill(Color.rgb(0, 0, 0, 0.6));
                ctx.fillRoundRect(x + 10, y - 32, 120, 24, 5, 5);
                ctx.setFill(Color.WHITE);
                ctx.setFont(Font.font("System", 14));
                ctx.fillText(marker.label() != null ? marker.label() : marker.id(),
                        x + 15, y - 16);
            }
        }
    }

    private record TileKey(TileLayer layer, int tz, int tx, int ty) {}
}