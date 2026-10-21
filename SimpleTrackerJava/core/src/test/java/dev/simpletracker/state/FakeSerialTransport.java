package dev.simpletracker.state;

import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;

import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/**
 * Scriptable in-memory serial device for provider tests. Replies to each
 * command (optionally a sequence of responses) synchronously, as a real
 * ground station would once the write is flushed.
 */
public final class FakeSerialTransport implements SerialTransport {

    volatile boolean open;
    public final List<String> sent = new ArrayList<>();
    public final Map<String, String> responses = new LinkedHashMap<>();
    public final Map<String, Deque<String>> sequences = new LinkedHashMap<>();
    public final List<String> ports = new ArrayList<>();

    private volatile Consumer<String> dataListener;
    private volatile Consumer<Object> errorListener;
    private volatile Runnable doneListener;

    public FakeSerialTransport() {
        List<String> initial = List.of(
                "/dev/ttyACM0", "/dev/ttyACM1", "/dev/ttyACM2", "/dev/ttyACM3",
                "/dev/ttyACM4", "/dev/ttyACM5");
        ports.addAll(initial);
    }

    public void defaultResponses() {
        responses.put("UID", "A1B2C3D4");
        responses.put("SCAN", "OK");
        responses.put("PAIR", "OK");
        responses.put("C", "OK");
        responses.put("L", "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47");
        responses.put("R", "A1B2C3D4 $GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47 -42");
        responses.put("GET", "10");
    }

    @Override
    public List<String> listPorts() {
        return new ArrayList<>(ports);
    }

    @Override
    public SerialDeviceInfo getDeviceInfo(String portName) {
        if (!ports.contains(portName)) {
            return null;
        }
        return new SerialDeviceInfo(portName, "SimpleTracker Ground Station",
                null, 0xcafe, 0x4000, null);
    }

    @Override
    public List<SerialDeviceInfo> getSimpleTrackerDevices() {
        List<SerialDeviceInfo> devices = new ArrayList<>();
        for (String p : ports) {
            SerialDeviceInfo info = getDeviceInfo(p);
            if (info != null && info.isSimpleTracker()) {
                devices.add(info);
            }
        }
        return devices;
    }

    @Override
    public boolean isOpen() {
        return open;
    }

    @Override
    public void flushInputBuffer() {
        // nothing buffered in a fake
    }

    @Override
    public boolean openPort(String portName, int baudRate) {
        if (!ports.contains(portName)) {
            return false;
        }
        open = true;
        return true;
    }

    @Override
    public void closePort() {
        open = false;
    }

    @Override
    public void send(String data) {
        sent.add(data);
        if (!open) {
            return;
        }
        String cmd = data;
        while (cmd.endsWith("\n") || cmd.endsWith("\r")) {
            cmd = cmd.substring(0, cmd.length() - 1);
        }
        String reply = replyFor(cmd);
        if (reply != null) {
            Consumer<String> cb = dataListener;
            if (cb != null) {
                cb.accept(reply);
            }
        }
    }

    private String replyFor(String cmd) {
        Deque<String> seq = sequences.get(cmd);
        if (seq != null && !seq.isEmpty()) {
            return seq.poll();
        }
        // Longest matching key wins so specific ("GET f") beats broad ("GET").
        String best = null;
        int bestLen = -1;
        for (Map.Entry<String, String> e : responses.entrySet()) {
            if (cmd.startsWith(e.getKey()) && e.getKey().length() > bestLen) {
                best = e.getValue();
                bestLen = e.getKey().length();
            }
        }
        return best != null ? best : "OK";
    }

    public void sequence(String cmd, String... replies) {
        Deque<String> seq = new ArrayDeque<>();
        for (String r : replies) {
            seq.add(r);
        }
        sequences.put(cmd, seq);
    }

    // The rest of the interface is only for real serial transports.

    @Override
    public void onDataReceived(Consumer<String> listener) {
        this.dataListener = listener;
    }

    @Override
    public void onError(Consumer<Object> listener) {
        this.errorListener = listener;
    }

    @Override
    public void onDone(Runnable listener) {
        this.doneListener = listener;
    }

    @Override
    public void dispose() {
        open = false;
    }

    static byte[] utf8(String s) {
        return s.getBytes(StandardCharsets.UTF_8);
    }
}