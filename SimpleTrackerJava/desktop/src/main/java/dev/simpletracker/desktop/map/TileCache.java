package dev.simpletracker.desktop.map;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/**
 * Disk-backed tile cache with a 30-day stale policy (mirrors the Flutter
 * app's cache provider). Stale tiles are refreshed on demand, falling back
 * to the cached copy if the network fetch fails.
 *
 * <p>Network fetches run on a bounded worker pool: parallel so tiles load
 * quickly, but capped so bursts stay polite to the tile server (notably
 * OpenStreetMap throttles clients that fire too many concurrent requests).
 * Requests for the same tile are deduplicated while in flight so a tile is
 * never fetched twice, and requests that never complete would otherwise wedge
 * the map, so each fetch is one attempt (the pane retries failed tiles on its
 * own cadence) and returns via a future that is always completed in bounded
 * time.
 */
public final class TileCache {

    /** Default max age before a cached tile is considered stale. */
    public static final Duration MAX_AGE = Duration.ofDays(30);

    private static final int WORKERS = 8;

    private final Path root;
    private final HttpClient http;
    private final ExecutorService worker = Executors.newFixedThreadPool(WORKERS, r -> {
        Thread t = new Thread(r, "tile-fetch");
        t.setDaemon(true);
        return t;
    });
    private final ConcurrentMap<String, CompletableFuture<byte[]>> pending = new ConcurrentHashMap<>();

    public TileCache(Path root) {
        this.root = root;
        this.http = HttpClient.newBuilder()
                .connectTimeout(Duration.ofSeconds(5))
                .followRedirects(HttpClient.Redirect.NORMAL)
                .build();
    }

    /** Returns cached bytes if fresh, or fetches + stores and returns them. */
    public byte[] getOrFetch(TileLayer layer, int z, int x, int y) throws IOException {
        Path file = tileFile(layer, z, x, y);
        byte[] cached = readIfFresh(file);
        if (cached != null) {
            return cached;
        }
        try {
            byte[] fresh = fetchAsync(layer, z, x, y).join();
            if (fresh != null) {
                store(file, fresh);
                return fresh;
            }
        } catch (Exception e) {
            throw new IOException("Tile fetch failed: " + e.getMessage(), e);
        }
        return Files.exists(file) ? Files.readAllBytes(file) : null;
    }

    /** Asynchronous fetch that stores the result; no-op if already cached. */
    public CompletableFuture<byte[]> fetchAsync(TileLayer layer, int z, int x, int y) {
        Path file = tileFile(layer, z, x, y);
        try {
            byte[] cached = readIfFresh(file);
            if (cached != null) {
                return CompletableFuture.completedFuture(cached);
            }
        } catch (IOException ignored) {
            // fall through to network
        }
        String id = id(layer, z, x, y);
        CompletableFuture<byte[]> result = pending.get(id);
        if (result != null) {
            return result; // already in flight; share it
        }
        CompletableFuture<byte[]> created = new CompletableFuture<>();
        CompletableFuture<byte[]> raced = pending.putIfAbsent(id, created);
        if (raced != null) {
            return raced;
        }
        worker.execute(() -> {
            try {
                attempt(layer, z, x, y, file, created);
            } finally {
                pending.remove(id);
            }
        });
        return created.orTimeout(25, TimeUnit.SECONDS);
    }

    /** One network attempt; always completes the result (bytes or null). */
    private void attempt(TileLayer layer, int z, int x, int y, Path file,
                         CompletableFuture<byte[]> result) {
        long st = System.nanoTime();
        byte[] bytes = null;
        try {
            HttpRequest request = HttpRequest.newBuilder()
                    .uri(URI.create(layer.url(z, x, y)))
                    .header("User-Agent", "Mozilla/5.0 (SimpleTracker/0.1) JavaFX ground station")
                    .timeout(Duration.ofSeconds(15))
                    .GET()
                    .build();
            HttpResponse<byte[]> response = http.send(request, HttpResponse.BodyHandlers.ofByteArray());
            long ms = (System.nanoTime() - st) / 1_000_000;
            int len = response.body() == null ? 0 : response.body().length;
            dev.simpletracker.desktop.ui.UiErrorLog.record(
                    "tile: " + response.statusCode() + " " + layer.name() + "/" + z + "/" + x + "/" + y
                            + " " + ms + "ms len=" + len, null);
            if (response.statusCode() == 200) {
                bytes = response.body();
                storeQuietly(file, bytes);
            }
        } catch (Exception e) {
            long ms = (System.nanoTime() - st) / 1_000_000;
            dev.simpletracker.desktop.ui.UiErrorLog.record(
                    "tile: EX " + layer.name() + "/" + z + "/" + x + "/" + y
                            + " " + ms + "ms " + e, null);
        }
        result.complete(bytes != null && bytes.length > 0 ? bytes : null);
    }

    /** Synchronous fetch (used for warming/prefetch); swallows errors. */
    public void prewarm(TileLayer layer, int z, int x, int y) {
        try {
            getOrFetch(layer, z, x, y);
        } catch (IOException ignored) {
            // silent: offline maps gracefully degrade to placeholders
        }
    }

    private byte[] readIfFresh(Path file) throws IOException {
        if (!Files.isRegularFile(file)) {
            return null;
        }
        long ageMillis = System.currentTimeMillis() - Files.getLastModifiedTime(file).toMillis();
        if (ageMillis <= MAX_AGE.toMillis()) {
            return Files.readAllBytes(file);
        }
        return null;
    }

    private void store(Path file, byte[] bytes) throws IOException {
        Files.createDirectories(file.getParent());
        Files.write(file, bytes);
    }

    private void storeQuietly(Path file, byte[] bytes) {
        if (bytes == null) {
            return;
        }
        try {
            store(file, bytes);
        } catch (IOException ignored) {
            // cache is best-effort
        }
    }

    private Path tileFile(TileLayer layer, int z, int x, int y) {
        return root.resolve(layer.name()).resolve(String.valueOf(z))
                .resolve(String.valueOf(x)).resolve(y + ".png");
    }

    private static String id(TileLayer layer, int z, int x, int y) {
        return layer.name() + "/" + z + "/" + x + "/" + y;
    }

    /** Probe hook for tests. */
    Path root() {
        return root;
    }

    /** Convenience for tests: reference into a temp dir. */
    public static TileCache withTempRoot() throws IOException {
        return new TileCache(Files.createTempDirectory("simpletracker-tiles"));
    }
}