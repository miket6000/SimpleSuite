package dev.simpletracker.desktop.map;

/** A slippy-map tile source; each layer has its own URL template and cache key. */
public enum TileLayer {

    OSM("OSM", "https://tile.openstreetmap.org/{z}/{x}/{y}.png"),
    SATELLITE("Satellite",
            "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"),
    TERRAIN("Terrain",
            "https://server.arcgisonline.com/ArcGIS/rest/services/World_Topo_Map/MapServer/tile/{z}/{y}/{x}");

    private final String displayName;
    private final String template;

    TileLayer(String displayName, String template) {
        this.displayName = displayName;
        this.template = template;
    }

    public String displayName() {
        return displayName;
    }

    @Override
    public String toString() {
        return displayName;
    }

    public String url(int z, int x, int y) {
        return template
                .replace("{z}", String.valueOf(z))
                .replace("{x}", String.valueOf(x))
                .replace("{y}", String.valueOf(y));
    }
}