package dev.simpletracker.platform;

import java.util.List;
import java.util.function.Consumer;

/**
 * Cross-platform serial service facade. Implementations provide the platform
 * serial stack (desktop: jSerialComm; Android: usb-serial host API).
 *
 * <p>Implementations frame incoming bytes into complete {@code \n}-terminated
 * (or timeout-flushed) lines and invoke {@link #onDataReceived} exactly once per
 * line. {@link LineFramer} is provided in this package for reuse.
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

    /** Send raw bytes (UTF-8). */
    void send(String data);

    /** Invoked on the serial read thread with complete decoded lines. */
    void onDataReceived(Consumer<String> listener);

    /** Invoked when the transport hits a read/send error. */
    void onError(Consumer<Object> listener);

    /** Invoked when the input stream is closed unexpectedly. */
    void onDone(Runnable listener);

    /** Dispose all resources. */
    void dispose();
}