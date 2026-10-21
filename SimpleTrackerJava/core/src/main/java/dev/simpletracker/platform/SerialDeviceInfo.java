package dev.simpletracker.platform;

/** Device information for a detected serial port. */
public record SerialDeviceInfo(
        String portName,
        String productName,
        String manufacturerName,
        Integer vendorId,
        Integer productId,
        String serialNumber) {

    /**
     * True if this is a SimpleTracker device
     * (VID=0xcafe, PID=0x4000, or product name contains "SimpleTracker").
     */
    public boolean isSimpleTracker() {
        if (vendorId != null && vendorId == 0xcafe && productId != null && productId == 0x4000) {
            return true;
        }
        return productName != null && productName.toLowerCase().contains("simpletracker");
    }

    @Override
    public String toString() {
        return portName + " (" + (productName != null ? productName
                : manufacturerName != null ? manufacturerName : "Unknown") + ")";
    }
}