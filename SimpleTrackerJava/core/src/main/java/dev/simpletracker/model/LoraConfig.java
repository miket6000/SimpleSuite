package dev.simpletracker.model;

/**
 * Immutable LoRa radio configuration used for pairing and channel switching.
 */
public record LoraConfig(long frequencyHz, int spreadingFactor, int bandwidth,
                         int codingRate, int txPower) {

    /** Compact constructor keeping the 3-arg discovery shape. */
    public LoraConfig {
    }

    /** 3-arg convenience for the discovery channel and presets. */
    public LoraConfig(long frequencyHz, int spreadingFactor, int bandwidth) {
        this(frequencyHz, spreadingFactor, bandwidth, 1, 22);
    }

    /** Default discovery channel (all devices boot to this). */
    public static final LoraConfig DISCOVERY = new LoraConfig(434_000_000, 9, 3);

    /** Format as space-separated parameters for serial commands (v1 legacy). */
    public String toParams() {
        return frequencyHz + " " + spreadingFactor + " " + bandwidth;
    }

    @Override
    public String toString() {
        return "LoraConfig(freq=" + frequencyHz + ", sf=" + spreadingFactor + ", bw=" + bandwidth + ")";
    }
}