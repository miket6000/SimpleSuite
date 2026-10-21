package dev.simpletracker.state;

import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Replays a captured {@code *.log} from the Flutter app into the Java serial
 * pipeline. Each {@code [SERIAL ] &gt; cmd} line maps to the following
 * {@code &lt; response} line; unmatched commands fall back to "OK".
 */
final class ReplayTransport implements SerialTransport {

    private static final Pattern SEND = Pattern.compile("\\[SERIAL\\s*\\] > (.*)");
    private static final Pattern REPLY = Pattern.compile("\\[SERIAL\\s*\\] < (.*)");

    private record Entry(String command, String reply) {}

    private final List<Entry> entries = new ArrayList<>();
    private int cursor;

    final List<String> sent = new ArrayList<>();
    volatile boolean open;
    private volatile Consumer<String> dataListener;

    private ReplayTransport() {
    }

    static ReplayTransport fromLog(Path logPath) throws Exception {
        ReplayTransport transport = new ReplayTransport();
        String content = new String(Files.readAllBytes(logPath), StandardCharsets.UTF_8);
        List<String> lines = List.of(content.split("\r?\n"));
        Entry pending = null;
        for (String line : lines) {
            Matcher send = SEND.matcher(line);
            if (send.find()) {
                String cmd = send.group(1);
                if (pending != null) {
                    transport.entries.add(pending);
                }
                pending = new Entry(cmd, "");
                continue;
            }
            Matcher reply = REPLY.matcher(line);
            if (reply.find()) {
                if (pending == null) {
                    continue; // unsolicited bytes
                }
                pending = new Entry(pending.command(), reply.group(1));
            }
        }
        if (pending != null) {
            transport.entries.add(pending);
        }
        return transport;
    }

    @Override
    public List<String> listPorts() {
        return List.of("/dev/ttyACM0");
    }

    @Override
    public SerialDeviceInfo getDeviceInfo(String portName) {
        return new SerialDeviceInfo(portName, "SimpleTracker Ground Station",
                null, 0xcafe, 0x4000, null);
    }

    @Override
    public List<SerialDeviceInfo> getSimpleTrackerDevices() {
        return getDeviceInfo(null) == null ? List.of() : List.of(getDeviceInfo("/dev/ttyACM0"));
    }

    @Override
    public boolean isOpen() {
        return open;
    }

    @Override
    public void flushInputBuffer() {
    }

    @Override
    public boolean openPort(String portName, int baudRate) {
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
        if (reply != null && dataListener != null) {
            dataListener.accept(reply);
        }
    }

    private String replyFor(String cmd) {
        for (int i = Math.max(cursor, 0); i < entries.size(); i++) {
            Entry entry = entries.get(i);
            if (entry.command().equals(cmd)) {
                cursor = i + 1;
                return entry.reply();
            }
        }
        return "OK";
    }

    @Override
    public void onDataReceived(Consumer<String> listener) {
        this.dataListener = listener;
    }

    @Override
    public void onError(Consumer<Object> listener) {
    }

    @Override
    public void onDone(Runnable listener) {
    }

    @Override
    public void dispose() {
        open = false;
    }

    int parsedEntries() {
        return entries.size();
    }

    static byte[] utf8(String s) {
        return s.getBytes(StandardCharsets.UTF_8);
    }
}