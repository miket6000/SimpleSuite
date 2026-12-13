package dev.simpletracker.state;

import dev.simpletracker.logic.TelemetryTracker;
import dev.simpletracker.logic.v2.V2Events;
import dev.simpletracker.model.ChannelPreset;
import dev.simpletracker.model.DiscoveredDevice;
import dev.simpletracker.model.GpsFix;
import dev.simpletracker.model.LoraConfig;
import dev.simpletracker.model.Setting;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerState;
import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;
import dev.simpletracker.service.GroundStationService;
import dev.simpletracker.service.LoggingService;
import dev.simpletracker.service.SettingsService;
import dev.simpletracker.model.v2.V2Protocol;

import java.nio.file.Path;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/**
 * Central application state machine (Phase 6.3 event renders). Owns the
 * {@link TrackerState}, delegates all serial work to the V2
 * {@link GroundStationService}, and renders device events:
 *
 * <p>DISCOVER → merge {@code EVT_DISCOVERED} → {@code EVT_DISCOVERY_DONE}
 * ends the window; SUBSCRIBE AUTO_PAIR → PAIRING until
 * {@code EVT_PAIR_STATUS}; steady {@code EVT_TELEMETRY}; {@code
 * EVT_OFFLINE} → stale row; {@code EVT_OVERFLOW} → log + resync cue.
 *
 * <p>v2.0 SCOPE DECISIONS (entry gate): the v1 channel sweep and
 * free-channel busy audit are dropped (EVT_LORA_RX cannot support them);
 * channel choice keeps the reserved-channels bookkeeping. The local GPS
 * fix streams via SUBSCRIBE flags bit 1 (LOCAL_FIX_STREAM).
 */
public final class TrackerProvider {

    private static final long PORT_SCAN_INTERVAL_MS = 2000;
    private static final long UI_REFRESH_INTERVAL_MS = 1000;
    private static final long VOLTAGE_INTERVAL_MS = 30_000;
    private static final long PAIR_STATUS_BUDGET_MS = 8_000;

    private final LoggingService log;
    private final GroundStationService gs;
    private final SettingsService settings;
    private final TelemetryTracker tracker = new TelemetryTracker();
    private final ExecutorService executor;
    private final ScheduledExecutorService scheduler;
    private final List<Runnable> listeners = new CopyOnWriteArrayList<>();

    private volatile TrackerState state = TrackerState.DISCONNECTED;
    private volatile String selectedPort;
    private volatile List<String> availablePorts = List.of();
    private volatile Map<String, DiscoveredDevice> discovered = Collections.emptyMap();
    private volatile String selectedRemoteUID;
    private volatile int caps;

    /** Channels PAIR'd to a device this session (channel index -> uid). */
    private final Map<Integer, String> reservedChannels = new LinkedHashMap<>();
    private volatile int nextChannelIndex = 1;

    private ScheduledFuture<?> portScanTimer;
    private ScheduledFuture<?> uiRefreshTimer;
    private ScheduledFuture<?> voltageTimer;
    private volatile boolean connectInProgress;
    private volatile boolean discoverActive;

    // --------------------------------------------------------------- construction

    private TrackerProvider(GroundStationService gs, LoggingService log,
                            SettingsService settings, ExecutorService executor,
                            ScheduledExecutorService scheduler) {
        this.gs = gs;
        this.log = log;
        this.settings = settings;
        this.executor = executor != null ? executor : daemonExecutor();
        this.scheduler = scheduler != null ? scheduler : daemonScheduler();
        gs.setOnDisconnected(this::handleDisconnection);
        gs.setEventListener(this::handleEvent);
        log.setOnNewEntry(this::notifyListeners);
    }

    public static TrackerProvider create(SerialTransport transport) {
        LoggingService log = new LoggingService();
        GroundStationService gs = new GroundStationService(transport, log);
        gs.wireTransportEvents();
        SettingsService settings = new SettingsService(gs, log);
        return new TrackerProvider(gs, log, settings, null, null);
    }

    public void start(Path logDirectory) {
        try {
            log.init(logDirectory);
        } catch (Exception e) {
            System.err.println("Log init failed: " + e.getMessage());
        }
        executor.execute(this::startPortScanner);
    }

    // --------------------------------------------------------------- listeners

    public void addListener(Runnable listener) { listeners.add(listener); }
    public void removeListener(Runnable listener) { listeners.remove(listener); }

    private void notifyListeners() {
        for (Runnable listener : listeners) {
            try {
                listener.run();
            } catch (RuntimeException e) {
                System.err.println("Listener error: " + e);
            }
        }
    }

    // --------------------------------------------------------------- getters (UI-safe)

    public TrackerState state() { return state; }
    public boolean isConnected() {
        return state != TrackerState.DISCONNECTED && state != TrackerState.CONNECTING;
    }
    public boolean isScanning() { return state == TrackerState.SCANNING; }
    public boolean isPaired() { return state == TrackerState.TRACKING; }
    public String groundStationUid() { return gs.groundStationUid(); }
    public String selectedPort() { return selectedPort; }
    public List<String> availablePorts() { return availablePorts; }
    public Map<String, DiscoveredDevice> discoveredDevices() { return discovered; }
    public String selectedRemoteUID() { return selectedRemoteUID; }
    public TelemetryModel telemetry() { return tracker.telemetry(); }
    public boolean remotePacketHasFix() { return tracker.lastPacketHadFix(); }
    public boolean isRemoteOnline() { return tracker.isRemoteOnline() && isConnected(); }
    public Double lastPacketAge() {
        java.time.Instant t = tracker.lastRemotePacketTime();
        return t == null ? null : (System.currentTimeMillis() - t.toEpochMilli()) / 1000.0;
    }
    public List<String> logs() { return log.log(); }
    public Path logFilePath() { return log.currentLogPath(); }
    public Map<String, Setting> settings() { return settings.settings(); }

    // --------------------------------------------------------------- device events (6.3)

    private void handleEvent(GroundStationService.DeviceEvent event) {
        // all device events render on the state-machine thread
        executor.execute(() -> {
            // one malformed event must not kill the state task
            try {
                renderEvent(event.event());
            } catch (RuntimeException e) {
                log.error("Event render failed: " + e);
            }
            notifyListeners();
        });
    }

    private void renderEvent(Object render) {
            if (render == null) {
                return;
            }
            if (render instanceof dev.simpletracker.logic.v2.V2Events.Discovered d) {
                mergeDevice(d.uid(), d.rssi());
                log.info("Discovered " + d.uid() + " (RSSI " + d.rssi() + ")");
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.DiscoveryDone done) {
                if (discoverActive) {
                    discoverActive = false;
                    if (state == TrackerState.SCANNING) {
                        transition(TrackerState.IDLE);
                    }
                    log.info("Discovery done: " + done.count() + " device(s)");
                }
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.PairStatus ps) {
                handlePairStatus(ps.uid(), ps.statusCode());
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.Telemetry t) {
                // only the selected (or in-flight pair target) uid renders
                // into the single telemetry slot; a stray device-side row
                // must not flip tiles or "confirm" an unrelated pair
                if (t.uid().equals(selectedRemoteUID)) {
                    tracker.updateRemote(t.fix(), t.rssi(), t.uid());
                    if (state == TrackerState.PAIRING) {
                        // first telemetry confirms the pair even without EVT_PAIR_STATUS
                        transition(TrackerState.TRACKING);
                        startVoltageTimer();
                    }
                }
            } else if (render instanceof GpsFix fix) {
                // EVT_LOCAL_FIX decodes to a bare GpsFix (V2Events.parse)
                tracker.setLocalFix(fix);
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.Voltage v) {
                log.info("Battery " + v.uid() + ": " + v.mv() + " mV (RSSI "
                        + v.rssi() + ")");
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.Offline off) {
                if (off.uid().equals(selectedRemoteUID)) {
                    tracker.markOffline();
                    log.info("Tracker " + off.uid() + " offline (age "
                            + off.ageSeconds() + " s)");
                }
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.LoraRx rx) {
                log.info("LoRa RX from " + rx.uid() + " (" + rx.len() + " B)");
            } else if (render instanceof dev.simpletracker.logic.v2.V2Events.Overflow ov) {
                log.warning("Event queue overflow: " + ov.dropped()
                        + " dropped (last seq " + ov.lastEvtSeq() + ") - resyncing");
                tracker.markOffline();
            }
    }

    private void handlePairStatus(String uid, int statusCode) {
        V2Protocol.PairStatus status = V2Protocol.PairStatus.from(statusCode);
        switch (status) {
            case ACKED -> {
                log.info("Pair ACKED for " + uid);
                selectedRemoteUID = uid;
                DiscoveredDevice d = discovered.get(uid);
                if (d != null) {
                    d.setPaired(true);
                }
                reservedChannels.put(nextChannelIndex % 24, uid);
                nextChannelIndex++;
                transition(TrackerState.TRACKING);
                startVoltageTimer();
            }
            case TIMEOUT -> {
                log.warning("Pair timed out for " + uid);
                if (state == TrackerState.PAIRING) {
                    transition(TrackerState.IDLE);
                }
            }
            case REJECTED -> {
                log.warning("Pair rejected for " + uid);
                if (state == TrackerState.PAIRING) {
                    transition(TrackerState.IDLE);
                }
            }
        }
    }

    // --------------------------------------------------------------- connection

    private void connect() {
        if (selectedPort == null || connectInProgress) {
            return;
        }
        connectInProgress = true;
        try {
            transition(TrackerState.CONNECTING);

            String uid = gs.connect(selectedPort);
            if (uid == null) {
                transition(TrackerState.DISCONNECTED);
                return;
            }
            caps = gs.caps();

            // GAP L: with CAP_LOCAL_FIX_STREAM the GS's own GPS streams as
            // EVT_LOCAL_FIX behind the uid=0 pseudo-row (spec 4.8 flags
            // bit 1) - this is what feeds the map's local marker and the
            // distance/bearing/elevation tiles.
            if (gs.capsHas(V2Protocol.CAP_LOCAL_FIX_STREAM)) {
                log.serial(gs.subscribe("00000000", 0x02)
                        ? "> SUBSCRIBE uid=0 LOCAL_FIX_STREAM (OK)"
                        : "> SUBSCRIBE uid=0 LOCAL_FIX_STREAM rejected");
            }

            settings.loadFromDevice();
            transition(TrackerState.IDLE);

            // Re-subscribe the previously tracked device (AUTO_PAIR replays
            // the pair server-side when it is already paired).
            String previous = selectedRemoteUID;
            if (previous != null && discovered.containsKey(previous)) {
                log.info("Re-subscribing " + previous);
                selectRemoteUID(previous);
            }
        } catch (Exception e) {
            log.error("Connect error: " + e);
            transition(TrackerState.DISCONNECTED);
        } finally {
            connectInProgress = false;
        }
    }

    private void disconnect() {
        connectInProgress = false;
        stopVoltageTimer();
        tracker.resetRemoteTracking();
        gs.disconnect();
        transition(TrackerState.DISCONNECTED);
    }

    private boolean autoDetectAndConnect() {
        try {
            List<SerialDeviceInfo> devices = gs.getSimpleTrackerDevices();
            if (devices.size() == 1) {
                selectedPort = devices.get(0).portName();
                notifyListeners();
                connect();
                return true;
            }
        } catch (Exception e) {
            log.error("Auto-detect failed: " + e);
        }
        return false;
    }

    private void startPortScanner() {
        portScanTimer = scheduler.scheduleAtFixedRate(this::portScanTick,
                PORT_SCAN_INTERVAL_MS, PORT_SCAN_INTERVAL_MS, TimeUnit.MILLISECONDS);
    }

    private void portScanTick() { executor.execute(this::doPortScan); }

    private void doPortScan() {
        try {
            List<String> currentPorts = gs.listPorts();
            boolean changed = !currentPorts.equals(availablePorts);
            boolean selectedStillExists = selectedPort == null
                    || currentPorts.contains(selectedPort);
            if (changed || !selectedStillExists) {
                availablePorts = List.copyOf(currentPorts);
                if (!selectedStillExists) {
                    selectedPort = null;
                    if (isConnected()) {
                        disconnect();
                    }
                }
                notifyListeners();
            }
            if (state == TrackerState.DISCONNECTED && !connectInProgress) {
                autoDetectAndConnect();
            }
        } catch (Exception e) {
            System.err.println("Port scanner error: " + e);
        }
    }

    private void handleDisconnection() {
        connectInProgress = false;
        stopVoltageTimer();
        discoverActive = false;
        tracker.resetRemoteTracking();
        transition(TrackerState.DISCONNECTED);
    }

    private void scheduleAfter(long ms, Runnable task) {
        scheduler.schedule(() -> executor.execute(task), ms, TimeUnit.MILLISECONDS);
    }

    private void transition(TrackerState newState) {
        if (state == newState) return;
        log.state(state.name(), newState.name());
        state = newState;
        notifyListeners();
    }

    // --------------------------------------------------------------- discovery

    public void clearDiscoveredDevices() {
        executor.execute(() -> {
            discovered = Collections.emptyMap();
            selectedRemoteUID = null;
            notifyListeners();
        });
    }

    private void mergeDevice(String uid, int rssi) {
        Map<String, DiscoveredDevice> next = new LinkedHashMap<>(discovered);
        DiscoveredDevice existing = next.get(uid);
        if (existing != null) {
            existing.setRssi(rssi);
        } else {
            next.put(uid, new DiscoveredDevice(uid, rssi, null, null, false));
        }
        discovered = Collections.unmodifiableMap(next);
    }

    public void startScan() {
        executor.execute(() -> {
            if (!isConnected()) {
                return;
            }
            discovered = Collections.emptyMap();
            transition(TrackerState.SCANNING);
            discoverActive = true;
            log.serial("> DISCOVER window=6000");
            if (!gs.discover()) {
                log.error("DISCOVER rejected");
                discoverActive = false;
                transition(TrackerState.IDLE);
            }
        });
    }

    public void stopScan() {
        executor.execute(() -> {
            discoverActive = false;
            if (gs.discoverCancel()) {
                log.serial("> DISCOVER_CANCEL");
            }
            if (state == TrackerState.SCANNING) {
                transition(TrackerState.IDLE);
            }
        });
    }

    // --------------------------------------------------------------- subscribe / pair

    public void selectRemoteUID(String uid) {
        executor.execute(() -> {
            if (uid != null && !discovered.containsKey(uid)) {
                return;
            }
            String previous = selectedRemoteUID;
            if (uid == null && previous != null && isConnected()) {
                // unsubscribe the device-side row BEFORE dropping the local
                // reference (uidBytes(null) would throw inside this task and
                // wedge the state thread)
                gs.unsubscribe(previous);
            }
            selectedRemoteUID = uid;
            notifyListeners();

            if (uid != null && isConnected()) {
                stopVoltageTimer();
                transition(TrackerState.PAIRING);
                // SUBSCRIBE AUTO_PAIR: the firmware pairs (air round trip
                // <= 8 s) and streams EVT_PAIR_STATUS; telemetry confirms.
                long deadline = System.currentTimeMillis() + PAIR_STATUS_BUDGET_MS;
                if (!gs.subscribe(uid, 0x01)) {
                    log.error("SUBSCRIBE rejected for " + uid);
                    transition(TrackerState.IDLE);
                }
                // EVT_PAIR_STATUS / EVT_TELEMETRY renders complete the flow.
                log.serial("> SUBSCRIBE " + uid + " AUTO_PAIR (awaiting status)");
            } else if (uid == null && isConnected()) {
                stopVoltageTimer();
                tracker.resetRemoteTracking();
                transition(TrackerState.IDLE);
            }
            notifyListeners();
        });
    }

    // --------------------------------------------------------------- voltage

    private void startVoltageTimer() {
        stopVoltageTimer();
        voltageTimer = scheduler.scheduleAtFixedRate(() -> executor.execute(() -> {
            String uid = selectedRemoteUID;
            if (uid != null && isConnected()) {
                gs.voltageReq(uid);
            }
        }), VOLTAGE_INTERVAL_MS, VOLTAGE_INTERVAL_MS, TimeUnit.MILLISECONDS);
    }

    private void stopVoltageTimer() {
        if (voltageTimer != null) {
            voltageTimer.cancel(false);
            voltageTimer = null;
        }
    }

    public void requestVoltage(String uid) {
        executor.execute(() -> {
            if (isConnected()) {
                gs.voltageReq(uid);
            }
        });
    }

    // --------------------------------------------------------------- settings / misc

    public boolean uploadSettings() {
        final boolean[] result = new boolean[1];
        runAndAwait(() -> result[0] = settings.uploadToDevice());
        return result[0];
    }

    public void applyChannelPreset(ChannelPreset preset) {
        executor.execute(() -> {
            settings.applyChannelPreset(preset);
            notifyListeners();
        });
    }

    public void selectPort(String port) {
        executor.execute(() -> {
            selectedPort = port;
            notifyListeners();
        });
    }

    public void requestConnect() { executor.execute(this::connect); }

    public void requestDisconnect() { executor.execute(this::disconnect); }

    public void dispose() {
        stopPortScanner();
        stopVoltageTimer();
        gs.dispose();
        executor.shutdownNow();
        scheduler.shutdownNow();
    }

    private void stopPortScanner() {
        if (portScanTimer != null) {
            portScanTimer.cancel(false);
            portScanTimer = null;
        }
        if (uiRefreshTimer != null) {
            uiRefreshTimer.cancel(false);
            uiRefreshTimer = null;
        }
    }

    private void runAndAwait(Runnable task) {
        try {
            executor.submit(task).get(15, TimeUnit.SECONDS);
        } catch (Exception e) {
            log.error("runAndAwait: " + e.getMessage());
        }
    }

    private static ExecutorService daemonExecutor() {
        return Executors.newSingleThreadExecutor(r -> {
            Thread t = new Thread(r, "tracker-state");
            t.setDaemon(true);
            return t;
        });
    }

    private static ScheduledExecutorService daemonScheduler() {
        return Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "tracker-timers");
            t.setDaemon(true);
            return t;
        });
    }
}
