package dev.simpletracker.desktop.serial;

import com.fazecast.jSerialComm.SerialPort;
import com.fazecast.jSerialComm.SerialPortDataListener;
import com.fazecast.jSerialComm.SerialPortEvent;
import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;

/**
 * Desktop {@link SerialTransport} backed by jSerialComm.
 *
 * <p>Raw byte transport (Phase 6.2): incoming bytes are handed to
 * {@code onDataReceived} unframed — V2 framing lives in
 * {@code V2FrameCodec}. DTR/RTS are asserted explicitly after open: the
 * firmware gates transmission on {@code tud_cdc_n_connected()}, which is
 * DTR-driven. Port names are presented as full device paths on Unix
 * ({@code /dev/ttyACM0}) and {@code COMx} on Windows.
 */
public final class JSerialCommTransport implements SerialTransport {

    private static final boolean IS_UNIX = !System.getProperty("os.name", "").toLowerCase().startsWith("win");

    /** Maximum bytes jSerialComm delivers per event; we drain up to 4KiB. */
    private static final int MAX_READ_BYTES = 4096;

    private volatile Consumer<byte[]> listener;
    private volatile Consumer<Object> errorListener;
    private volatile Runnable doneListener;

    private SerialPort port;
    /** PORT_DISCONNECTED latches once — jSerialComm keeps firing it after
     *  the device is gone, which would otherwise spin the callback forever. */
    private final java.util.concurrent.atomic.AtomicBoolean doneFired =
            new java.util.concurrent.atomic.AtomicBoolean(false);

    // ------------------------------------------------------------------ wiring

    @Override
    public void onDataReceived(Consumer<byte[]> listener) {
        this.listener = listener;
    }

    @Override
    public void onError(Consumer<Object> listener) {
        this.errorListener = listener;
    }

    @Override
    public void onDone(Runnable listener) {
        this.doneListener = listener;
    }

    // ------------------------------------------------------------------ ports

    @Override
    public List<String> listPorts() {
        List<String> names = new ArrayList<>();
        for (SerialPort p : SerialPort.getCommPorts()) {
            names.add(displayName(p));
        }
        return names;
    }

    @Override
    public SerialDeviceInfo getDeviceInfo(String portName) {
        SerialPort found = findPort(portName);
        if (found == null) {
            return null;
        }
        int vid = found.getVendorID();
        int pid = found.getProductID();
        return new SerialDeviceInfo(
                displayName(found),
                found.getPortDescription(),
                null,
                vid != 0 ? vid : null,
                pid != 0 ? pid : null,
                null);
    }

    @Override
    public List<SerialDeviceInfo> getSimpleTrackerDevices() {
        List<SerialDeviceInfo> devices = new ArrayList<>();
        for (String name : listPorts()) {
            SerialDeviceInfo info = getDeviceInfo(name);
            if (info != null && info.isSimpleTracker()) {
                devices.add(info);
            }
        }
        return devices;
    }

    // ------------------------------------------------------------------ lifecycle

    @Override
    public boolean isOpen() {
        return port != null && port.isOpen();
    }

    @Override
    public void flushInputBuffer() {
        if (port != null) {
            try {
                port.flushIOBuffers();
            } catch (RuntimeException ignored) {
            }
        }
    }

    @Override
    public boolean openPort(String portName, int baudRate) {
        SerialPort found = findPort(portName);
        if (found == null) {
            return false;
        }
        doneFired.set(false);
        try {
            found.setBaudRate(baudRate);
            found.setNumDataBits(8);
            found.setNumStopBits(SerialPort.ONE_STOP_BIT);
            found.setParity(SerialPort.NO_PARITY);
            found.setFlowControl(SerialPort.FLOW_CONTROL_DISABLED);

            if (!found.openPort()) {
                return false;
            }
            // Explicit DTR/RTS assertion: the firmware gates TX on
            // tud_cdc_n_connected() (DTR-driven). jSerialComm's defaults
            // happen to work, but make it contract-visible.
            found.setDTR();
            found.setRTS();

            boolean registered = found.addDataListener(new SerialPortDataListener() {
                @Override
                public int getListeningEvents() {
                    return SerialPort.LISTENING_EVENT_DATA_AVAILABLE
                            | SerialPort.LISTENING_EVENT_PORT_DISCONNECTED;
                }

                @Override
                public void serialEvent(SerialPortEvent event) {
                    if (event.getEventType() == SerialPort.LISTENING_EVENT_DATA_AVAILABLE) {
                        drain(found);
                    } else if (event.getEventType() == SerialPort.LISTENING_EVENT_PORT_DISCONNECTED) {
                        // fire once, then stop listening and release the port
                        if (doneFired.compareAndSet(false, true)) {
                            try {
                                found.removeDataListener();
                            } catch (RuntimeException ignored) {
                            }
                            try {
                                found.closePort();
                            } catch (RuntimeException ignored) {
                            }
                            port = null;
                            Runnable cb = doneListener;
                            if (cb != null) {
                                cb.run();
                            }
                        }
                    }
                }
            });
            if (!registered) {
                found.closePort();
                return false;
            }

            port = found;
            return true;
        } catch (RuntimeException e) {
            Consumer<Object> err = errorListener;
            if (err != null) {
                err.accept(e);
            }
            return false;
        }
    }

    private void drain(SerialPort p) {
        try {
            int available = p.bytesAvailable();
            if (available <= 0) {
                return;
            }
            int toRead = Math.min(available, MAX_READ_BYTES);
            byte[] buffer = new byte[toRead];
            int read = p.readBytes(buffer, toRead);
            if (read > 0) {
                byte[] data = read == toRead ? buffer : java.util.Arrays.copyOf(buffer, read);
                Consumer<byte[]> cb = listener;
                if (cb != null) {
                    cb.accept(data);
                }
            }
        } catch (RuntimeException e) {
            Consumer<Object> err = errorListener;
            if (err != null) {
                err.accept(e);
            }
        }
    }

    @Override
    public void closePort() {
        if (port != null) {
            try {
                port.removeDataListener();
            } catch (RuntimeException ignored) {
            }
            try {
                port.closePort();
            } catch (RuntimeException ignored) {
            }
            port = null;
        }
    }

    @Override
    public void send(byte[] data) {
        if (port != null && port.isOpen()) {
            if (port.writeBytes(data, data.length) < 0) {
                Consumer<Object> err = errorListener;
                if (err != null) {
                    err.accept(new IllegalStateException("Port write failed"));
                }
            }
        } else {
            Consumer<Object> err = errorListener;
            if (err != null) {
                err.accept(new IllegalStateException("Port not open"));
            }
        }
    }

    @Override
    public void dispose() {
        closePort();
    }

    // ------------------------------------------------------------------ helpers

    private SerialPort findPort(String portName) {
        if (portName == null) {
            return null;
        }
        for (SerialPort p : SerialPort.getCommPorts()) {
            if (displayName(p).equals(portName)) {
                return p;
            }
        }
        // Fallback: jSerialComm can often resolve the path directly.
        try {
            return SerialPort.getCommPort(portName);
        } catch (RuntimeException e) {
            return null;
        }
    }

    private static String displayName(SerialPort p) {
        String name = p.getSystemPortName();
        return IS_UNIX ? "/dev/" + name : name;
    }
}