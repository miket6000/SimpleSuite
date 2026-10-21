package dev.simpletracker.service;

import dev.simpletracker.logic.SerialCommandQueue;
import dev.simpletracker.logic.SerialHandler;
import dev.simpletracker.model.LoraConfig;
import dev.simpletracker.model.TrackerData;
import dev.simpletracker.model.TrackerData.CommandStatus;
import dev.simpletracker.model.TrackerData.DiscoveryNoneResponse;
import dev.simpletracker.model.TrackerData.SettingResponse;
import dev.simpletracker.model.TrackerData.UidResponse;
import dev.simpletracker.platform.SerialTransport;

import java.util.List;
import java.util.concurrent.TimeUnit;

/**
 * High-level, typed blocking API for communicating with a SimpleTracker
 * ground station over USB serial.
 *
 * <p>Each public method maps to one command from the communication spec. It
 * owns the {@link SerialTransport} and {@link SerialCommandQueue}, handles
 * line-level framing, and returns strongly-typed response objects.
 *
 * <p>Methods are blocking: callers are expected to invoke them from a single
 * state-machine worker thread, never the UI thread.
 * Ported from {@code lib/services/ground_station_service.dart}.
 */
public final class GroundStationService {

    private final SerialTransport transport;
    private final SerialHandler handler = new SerialHandler();
    private final SerialCommandQueue commandQueue;
    private final LoggingService log;

    private boolean connected;
    private String groundStationUid;
    private String lastRawRemote; // tracks last R response for stale detection

    private Runnable onDisconnected;

    public GroundStationService(SerialTransport transport, LoggingService log) {
        this.transport = transport;
        this.log = log;
        this.commandQueue = new SerialCommandQueue(this::sendRaw);
    }

    public void setOnDisconnected(Runnable onDisconnected) {
        this.onDisconnected = onDisconnected;
    }

    public boolean isConnected() {
        return connected && transport.isOpen();
    }

    public String groundStationUid() {
        return groundStationUid;
    }

    // Connection lifecycle -----------------------------------------------------------

    public List<String> listPorts() {
        return transport.listPorts();
    }

    /** Detailed device info for a port, or null if unavailable. */
    public dev.simpletracker.platform.SerialDeviceInfo getDeviceInfo(String portName) {
        try {
            return transport.getDeviceInfo(portName);
        } catch (Exception e) {
            return null;
        }
    }

    /** Find all connected SimpleTracker devices. */
    public List<dev.simpletracker.platform.SerialDeviceInfo> getSimpleTrackerDevices() {
        try {
            return transport.getSimpleTrackerDevices();
        } catch (Exception e) {
            return List.of();
        }
    }

    /**
     * Open {@code portName} and query the ground station UID.
     *
     * @return the UID string on success, null on failure.
     */
    public String connect(String portName) {
        try {
            connected = transport.openPort(portName, 115200);
            if (!connected) {
                return null;
            }

            transport.flushInputBuffer();
            log.info("Connected to " + portName);

            String uidResult = getUid();
            if (uidResult != null) {
                groundStationUid = uidResult;
                log.info("Ground station UID: " + uidResult);
            }
            return groundStationUid;
        } catch (Exception e) {
            log.error("Connect failed: " + e);
            return null;
        }
    }

    /** Close the serial connection. Idempotent. */
    public void disconnect() {
        if (!connected) {
            return;
        }
        connected = false;
        groundStationUid = null;
        lastRawRemote = null;
        commandQueue.failAll("Disconnect requested");
        try {
            transport.closePort();
        } catch (Exception e) {
            System.err.println("Error closing port: " + e.getMessage());
        }
        log.info("Disconnected");
    }

    /** Dispose all resources. */
    public void dispose() {
        commandQueue.failAll("Service disposed");
        try {
            transport.dispose();
        } catch (Exception ignored) {
        }
    }

    // Command API ---------------------------------------------------------------------

    /** Get ground station UID (UID). */
    public String getUid() {
        String response = sendCommand("UID");
        if (response == null) {
            return null;
        }
        return handler.parse("UID", response) instanceof UidResponse r ? r.uid() : null;
    }

    /** Initiate device discovery scan (SCAN). */
    public boolean scan() {
        String response = sendCommand("SCAN");
        if (response == null) {
            return false;
        }
        return handler.parse("SCAN", response) instanceof CommandStatus s && s.response().equals("OK");
    }

    /** Poll discovery results (D). Returns a Discovery* response object. */
    public Object pollDiscovery() {
        String response = sendCommand("D");
        if (response == null) {
            return new DiscoveryNoneResponse();
        }
        return handler.parse("D", response);
    }

    /** Pair with a remote tracker (PAIR uid freq sf bw). */
    public boolean pair(String uid, LoraConfig config) {
        String cmd = "PAIR " + uid + " " + config.toParams();
        String response = sendCommand(cmd);
        if (response == null) {
            return false;
        }
        return handler.parse(cmd, response) instanceof CommandStatus s && s.response().equals("OK");
    }

    /**
     * Read last received LoRa message (R). Returns a typed response object, or
     * null if the response was empty / unchanged since the last call.
     */
    public Object readRemote() {
        String raw = sendCommand("R");
        if (raw == null || raw.equals(lastRawRemote)) {
            return null;
        }
        lastRawRemote = raw;
        return handler.parse("R", raw);
    }

    /**
     * Reset the stale-detection baseline. Call after a channel switch or before
     * pairing so the next readRemote() doesn't compare against a response from
     * a different context.
     */
    public void resetRemoteBaseline() {
        lastRawRemote = null;
    }

    /** Read local GPS sentence (L). */
    public Object readLocal() {
        String response = sendCommand("L");
        if (response == null) {
            return null;
        }
        return handler.parse("L", response);
    }

    /** Switch the ground station radio channel (C freq sf bw). */
    public boolean switchChannel(LoraConfig config) {
        String cmd = "C " + config.toParams();
        String response = sendCommand(cmd);
        if (response == null) {
            return false;
        }
        return handler.parse(cmd, response) instanceof CommandStatus s && s.response().equals("OK");
    }

    /** Send a raw LoRa transmission (T payload). */
    public boolean transmitRaw(String payload) {
        String cmd = "T " + payload;
        String response = sendCommand(cmd);
        if (response == null) {
            return false;
        }
        return handler.parse(cmd, response) instanceof CommandStatus s && s.response().equals("OK");
    }

    /** Get a device setting (GET label). */
    public Integer getSetting(String key) {
        String cmd = "GET " + key;
        String response = sendCommand(cmd);
        if (response == null) {
            return null;
        }
        return handler.parse(cmd, response) instanceof SettingResponse r ? r.value() : null;
    }

    /** Set a device setting (SET label value). */
    public boolean setSetting(String key, int value) {
        String cmd = "SET " + key + " " + value;
        String response = sendCommand(cmd);
        if (response == null) {
            return false;
        }
        return handler.parse(cmd, response) instanceof CommandStatus s && s.response().equals("OK");
    }

    /** Reboot the device (REBOOT). */
    public void reboot() {
        sendCommandNoResponse("REBOOT");
    }

    /** Factory reset the device (FACTORY). */
    public void factoryReset() {
        sendCommandNoResponse("FACTORY");
    }

    /** Send an arbitrary command (for the terminal screen); returns the raw response. */
    public String sendRawString(String command) {
        String response = sendCommand(command);
        return response != null ? response : "";
    }

    // Internal plumbing ---------------------------------------------------------------

    private void sendCommandNoResponse(String command) {
        if (!isConnected()) {
            return;
        }
        String cmdWithNewline = command.endsWith("\n") ? command : command + "\n";
        log.serial("> " + command.trim());
        commandQueue.enqueue(cmdWithNewline, false);
    }

    /**
     * Send a command through the queue and wait for the response.
     *
     * @return the raw response string, or null on error/timeout/disconnect.
     */
    private String sendCommand(String command) {
        if (!isConnected()) {
            return null;
        }
        String cmdWithNewline = command.endsWith("\n") ? command : command + "\n";
        log.serial("> " + command.trim());
        try {
            String response = commandQueue.enqueue(cmdWithNewline, true)
                    .get(SerialCommandQueue.DEFAULT_TIMEOUT_MILLIS + 1000, TimeUnit.MILLISECONDS);
            return response;
        } catch (Exception e) {
            log.error("Command failed [" + command + "]: " + e.getMessage());
            return null;
        }
    }

    /** Low-level synchronous send (called by the command queue). */
    private void sendRaw(String command) {
        if (!connected) {
            return;
        }
        transport.send(command);
    }

    /** Handle an incoming serial line from the transport. */
    private void onDataReceived(String raw) {
        String cleaned = raw.trim();
        if (cleaned.isEmpty()) {
            return;
        }
        log.serial("< " + cleaned);
        commandQueue.handleIncomingResponse(cleaned);
    }

    private void onTransportTermination(Object cause) {
        if (!connected) {
            return; // already handled - avoid double-fire
        }
        connected = false;
        groundStationUid = null;
        lastRawRemote = null;
        commandQueue.failAll("Connection lost: " + cause);
        try {
            transport.closePort();
        } catch (Exception ignored) {
        }
        Runnable cb = onDisconnected;
        if (cb != null) {
            cb.run();
        }
    }

    /** Wire transport callbacks. Must be called once after construction. */
    public void wireTransportEvents() {
        transport.onDataReceived(this::onDataReceived);
        transport.onError(t -> log.error("Transport error: " + t));
        transport.onDone(() -> onTransportTermination("Serial stream closed"));
    }
}