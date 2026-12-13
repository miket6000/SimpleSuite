package dev.simpletracker.platform;

import java.util.List;
import java.util.function.Consumer;

/**
 * Cross-platform serial service facade. Implementations provide the platform
 * serial stack (desktop: jSerialComm; Android: usb-serial host API).
 *
 * <p>Implementations deliver RAW bytes (pre-framing — the V2 protocol is
 * binary; framing happens in {@code V2FrameCodec}, never here). Implementations
 * MUST assert DTR/RTS after open: the firmware gates transmission on
 * {@code tud_cdc_n_connected()}, which is DTR-driven.
 */
public interface SerialTransport {

    /** Refresh and return the list of available serial ports. */
    List<String> listPorts();

    /** Detailed device info for a port, or null if unavailable. */
    SerialDeviceInfo getDeviceInfo(String portName);

    /** Device info for all ports filtered to SimpleTracker devices. */
    List<SerialDeviceInfo> getSimpleTrackerDevices();

    boolean isOpen();

    /** Clear any buffered input (and internal line buffer state). */
    void flushInputBuffer();

    /** Blocking open; returns false if the port cannot be opened. */
    boolean openPort(String portName, int baudRate);

    void closePort();

    /** Send raw bytes (binary V2 frames — no encoding). */
    void send(byte[] data);

    /** Invoked on the serial read thread with raw received bytes. */
    void onDataReceived(Consumer<byte[]> listener);

    /** Invoked when the transport hits a read/send error. */
    void onError(Consumer<Object> listener);

    /** Invoked when the input stream is closed unexpectedly. */
    void onDone(Runnable listener);

    /** Dispose all resources. */
    void dispose();
}