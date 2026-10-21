package dev.simpletracker.model;

/**
 * Immutable LoRa radio configuration used for pairing and channel switching.
 */
public record LoraConfig(long frequencyHz, int spreadingFactor, int bandwidth) {

    /** Default discovery channel (all devices boot to this). */
    public static final LoraConfig DISCOVERY = new LoraConfig(434_000_000, 9, 3);

    /** Format as space-separated parameters for serial commands. */
    public String toParams() {
        return frequencyHz + " " + spreadingFactor + " " + bandwidth;
    }

    @Override
    public String toString() {
        return "LoraConfig(freq=" + frequencyHz + ", sf=" + spreadingFactor + ", bw=" + bandwidth + ")";
    }
}