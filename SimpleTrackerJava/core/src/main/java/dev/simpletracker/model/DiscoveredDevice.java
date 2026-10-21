package dev.simpletracker.model;

/**
 * A remote tracker discovered via SCAN or channel scan.
 *
 * <p>{@code paired} distinguishes how the device was found:
 * <ul>
 *   <li>{@code false} - found via discovery scan, needs PAIR to negotiate.</li>
 *   <li>{@code true} - found on a channel scan or PAIR completed, just use C.</li>
 * </ul>
 *
 * <p>A tracking channel is only assigned lazily: discovery-owned devices have
 * {@code null} config/channel until the user connects to them, at which point a
 * free channel is audited and assigned (see TrackerProvider).
 */
public final class DiscoveredDevice {
    private final String uid;
    private int rssi;
    private LoraConfig trackingConfig;
    private String channelName;
    private boolean paired;

    public DiscoveredDevice(String uid, int rssi, LoraConfig trackingConfig,
                            String channelName, boolean paired) {
        this.uid = uid;
        this.rssi = rssi;
        this.trackingConfig = trackingConfig;
        this.channelName = channelName;
        this.paired = paired;
    }

    public String uid() { return uid; }
    public int rssi() { return rssi; }
    public void setRssi(int rssi) { this.rssi = rssi; }
    public LoraConfig trackingConfig() { return trackingConfig; }
    public String channelName() { return channelName; }
    public boolean isPaired() { return paired; }
    public void setPaired(boolean paired) { this.paired = paired; }

    /** Assign the negotiated tracking channel (only done once, at connect). */
    public void setTrackingChannel(LoraConfig trackingConfig, String channelName) {
        this.trackingConfig = trackingConfig;
        this.channelName = channelName;
    }

    /** Forget the channel (e.g. PAIR failed) so the next connect re-audits. */
    public void clearTrackingChannel() {
        this.trackingConfig = null;
        this.channelName = null;
    }

    /** Whether a tracking channel has been audited and assigned yet. */
    public boolean hasChannel() {
        return trackingConfig != null;
    }

    @Override
    public String toString() {
        return "DiscoveredDevice(" + uid + ", rssi=" + rssi
                + ", paired=" + paired + ", ch=" + (trackingConfig != null ? trackingConfig : "unassigned") + ")";
    }
}