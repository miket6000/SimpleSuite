package dev.simpletracker.state;

import dev.simpletracker.logic.TelemetryTracker;
import dev.simpletracker.model.ChannelPreset;
import dev.simpletracker.model.DiscoveredDevice;
import dev.simpletracker.model.LoraConfig;
import dev.simpletracker.model.ScanPhase;
import dev.simpletracker.model.Setting;
import dev.simpletracker.model.TelemetryModel;
import dev.simpletracker.model.TrackerData;
import dev.simpletracker.model.TrackerData.DiscoveryCompleteResponse;
import dev.simpletracker.model.TrackerData.DiscoveryNoneResponse;
import dev.simpletracker.model.TrackerData.DiscoveryWaitResponse;
import dev.simpletracker.model.TrackerData.LocalResponse;
import dev.simpletracker.model.TrackerData.PairAckResponse;
import dev.simpletracker.model.TrackerData.RemoteResponse;
import dev.simpletracker.model.TrackerData.RemoteUIDResponse;
import dev.simpletracker.model.TrackerData.VoltageResponse;
import dev.simpletracker.model.TrackerState;
import dev.simpletracker.platform.SerialDeviceInfo;
import dev.simpletracker.platform.SerialTransport;
import dev.simpletracker.service.GroundStationService;
import dev.simpletracker.service.LoggingService;
import dev.simpletracker.service.SettingsService;

import java.nio.file.Path;
import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;

/**
 * Central application state machine. Owns the {@link TrackerState}, delegates
 * all serial work to {@link GroundStationService}, and exposes telemetry for
 * the UI layer. Ported from {@code lib/providers/tracker_provider.dart}.
 *
 * <p>All internal state is mutated on a single {@link ExecutorService} thread;
 * long-running poll loops are cooperative (each step re-schedules itself), so
 * user actions are never starved. UI getters read volatile snapshots and are
 * safe to call from the FX thread.
 */
public final class TrackerProvider {

    private static final long PORT_SCAN_INTERVAL_MS = 2000;
    private static final long UI_REFRESH_INTERVAL_MS = 1000;
    /** Cadence for re-polling D while the ground station answers WAIT. */
    private static final long DISCOVERY_POLL_INTERVAL_MS = 2000;
    private static final int MAX_CHANNELS = 24;
    /** Dwell polls per channel during a connect-time free-channel audit. */
    private static final int AUDIT_POLLS_PER_CHANNEL = 4;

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
    private volatile int nextChannelIndex = 1;

    private volatile int channelScanCurrent;
    private volatile int channelScanTotal;
    private volatile ScanPhase scanPhase = ScanPhase.DISCOVERY;

    /**
     * Channels where the radio has recently heard any transmission. Built by the
     * sweep and connect-time audits; reset on each scan start. Only a fast
     * skip-list - the live audit is the final arbiter of "free".
     */
    private volatile Set<Integer> occupiedChannels = new LinkedHashSet<>();
    /** Channels PAIR'd to a device this session (channel index -> uid). */
    private final Map<Integer, String> reservedChannels = new LinkedHashMap<>();
    /** Non-null while a connect-time free-channel audit is in flight. */
    private volatile String allocationUid;
    private volatile long allocationToken;
    private volatile int allocationStep;
    private volatile String allocationError;

    private ScheduledFuture<?> portScanTimer;
    private ScheduledFuture<?> uiRefreshTimer;
    private volatile boolean connectInProgress;
    private volatile boolean pollActive;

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
        log.setOnNewEntry(this::notifyListeners);
    }

    public static TrackerProvider create(SerialTransport transport) {
        LoggingService log = new LoggingService();
        GroundStationService gs = new GroundStationService(transport, log);
        gs.wireTransportEvents();
        SettingsService settings = new SettingsService(gs, log);
        return new TrackerProvider(gs, log, settings, null, null);
    }

    /** Initialize logging (creates log file) and start the port scanner. */
    public void start(Path logDirectory) {
        try {
            log.init(logDirectory);
        } catch (Exception e) {
            System.err.println("Log init failed: " + e.getMessage());
        }
        executor.execute(this::startPortScanner);
    }

    // --------------------------------------------------------------- observers

    public void addListener(Runnable listener) {
        listeners.add(listener);
    }

    public void removeListener(Runnable listener) {
        listeners.remove(listener);
    }

    /** Fired on the state-machine thread after any UI-relevant change. */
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
    public boolean isConnected() { return state != TrackerState.DISCONNECTED && state != TrackerState.CONNECTING; }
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

    /** Seconds since the last unique remote packet, or null if none yet. */
    public Double lastPacketAge() {
        Instant last = tracker.lastUniqueRemotePacketTime();
        if (last == null) {
            return null;
        }
        return (System.currentTimeMillis() - last.toEpochMilli()) / 1000.0;
    }

    public List<String> logs() { return log.log(); }
    public Path logFilePath() { return log.currentLogPath(); }
    public Map<String, Setting> settings() { return settings.settings(); }

    public boolean isChannelSweeping() { return state == TrackerState.SCANNING && scanPhase == ScanPhase.CHANNEL_SWEEP; }
    public ScanPhase scanPhase() { return scanPhase; }
    public int channelScanCurrent() { return channelScanCurrent; }
    public int channelScanTotal() { return channelScanTotal; }

    /** True while a connect-time free-channel audit is walking channels. */
    public boolean isChannelAllocating() { return allocationUid != null; }
    /** Last channel-allocation failure message, or null if none. */
    public String allocationError() { return allocationError; }

    // --------------------------------------------------------------- connection

    /** All methods below must run on the executor thread. */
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

            // Load device settings
            settings.loadFromDevice();

            // Attempt to re-pair a previously tracked device (see Dart original).
            String previousUID = selectedRemoteUID;
            DiscoveredDevice previousDevice = previousUID != null ? discovered.get(previousUID) : null;

            if (previousDevice != null && previousDevice.isPaired() && previousDevice.trackingConfig() != null) {
                log.info("Reconnecting to " + previousUID + " on " + previousDevice.channelName());
                boolean ok = gs.switchChannel(previousDevice.trackingConfig());
                if (ok) {
                    transition(TrackerState.TRACKING);
                    startTrackingLoop();
                    return;
                }
                log.warning("Channel switch failed, falling back to idle");
            } else if (previousDevice != null && previousDevice.hasChannel()) {
                log.info("Re-pairing with previously tracked " + previousUID);
                gs.switchChannel(LoraConfig.DISCOVERY);
                transition(TrackerState.PAIRING);

                boolean ok = gs.pair(previousUID, previousDevice.trackingConfig());
                if (ok) {
                    gs.resetRemoteBaseline();
                    startTrackingLoop();
                    return;
                }
                log.warning("PAIR failed, falling back to idle");
            }

            gs.switchChannel(LoraConfig.DISCOVERY);
            transition(TrackerState.IDLE);
        } catch (Exception e) {
            log.error("Connect error: " + e);
            transition(TrackerState.DISCONNECTED);
        } finally {
            connectInProgress = false;
        }
    }

    private void disconnect() {
        connectInProgress = false;
        stopPolling();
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

    private void portScanTick() {
        executor.execute(this::doPortScan);
    }

    private void doPortScan() {
        try {
            List<String> currentPorts = gs.listPorts();

            boolean changed = !currentPorts.equals(availablePorts);
            boolean selectedStillExists = selectedPort == null || currentPorts.contains(selectedPort);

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

    // --------------------------------------------------------------- discovery

    /** Deliberately clear the discovered device list (only removal path). */
    public void clearDiscoveredDevices() {
        executor.execute(() -> {
            discovered = Collections.emptyMap();
            selectedRemoteUID = null;
            nextChannelIndex = 1;
            occupiedChannels = new LinkedHashSet<>();
            reservedChannels.clear();
            allocationUid = null;
            allocationError = null;
            notifyListeners();
        });
    }

    private void mergeDevice(String uid, int rssi) {
        Map<String, DiscoveredDevice> next = new LinkedHashMap<>(discovered);
        DiscoveredDevice existing = next.get(uid);
        if (existing != null) {
            existing.setRssi(rssi);
        } else {
            // Discovery gives no channel info, so leave the tracking channel
            // unassigned; a free channel is audited lazily when the user
            // connects to this device.
            next.put(uid, new DiscoveredDevice(uid, rssi, null, null, false));
            log.info("Registered " + uid + " (RSSI " + rssi + "), channel assigned on connect");
        }
        discovered = Collections.unmodifiableMap(next);
    }

    public void startScan() {
        executor.execute(() -> {
            if (!isConnected() || isScanning() || state == TrackerState.PAIRING
                    || state == TrackerState.TRACKING) {
                return;
            }
            stopPolling();
            // A scan owns the radio, so cancel any connect-time allocation.
            if (allocationUid != null) {
                log.info("Cancelling channel allocation, starting scan");
                allocationUid = null;
                allocationToken++;
            }
            // Occupancy is re-learned from the incoming sweep pass. Reserved
            // (PAIR'd) channels survive: they are genuinely in use.
            occupiedChannels = new LinkedHashSet<>();
            scanPhase = ScanPhase.DISCOVERY;
            transition(TrackerState.SCANNING);
            log.info("Combined scan started (discovery + channel sweep, repeating)");
            discoveryIteration();
        });
    }

    private void scanFinished() {
        if (state != TrackerState.SCANNING) {
            return;
        }
        if (isConnected()) {
            gs.switchChannel(LoraConfig.DISCOVERY);
        }
        transition(TrackerState.IDLE);
    }

    public void stopScan() {
        executor.execute(() -> {
            if (!isScanning()) {
                return;
            }
            scanFinished();
        });
    }

    // --------------------------------------------------------------- combined scan

    /** One discovery pass: SCAN, then poll D until the ground station answers. */
    private void discoveryIteration() {
        if (state != TrackerState.SCANNING || scanPhase != ScanPhase.DISCOVERY || !isConnected()) {
            scanFinished();
            return;
        }
        boolean ok = gs.scan();
        if (!ok) {
            scanFinished();
            return;
        }
        discoveryPoll();
    }

    private void discoveryPoll() {
        if (state != TrackerState.SCANNING || scanPhase != ScanPhase.DISCOVERY || !isConnected()) {
            scanFinished();
            return;
        }
        Object result = gs.pollDiscovery();
        if (result instanceof DiscoveryCompleteResponse complete) {
            for (TrackerData.ScanResult device : complete.devices()) {
                mergeDevice(device.uid(), device.rssi());
            }
            log.info("Discovery complete: " + complete.count() + " device(s), starting channel sweep");
            notifyListeners();
            startSweepPhase();
        } else if (result instanceof DiscoveryNoneResponse) {
            log.info("Discovery complete: no devices found, starting channel sweep");
            notifyListeners();
            startSweepPhase();
        } else {
            // DiscoveryWaitResponse (scan still running) or an unrecognised
            // reply: keep polling until the response proves the scan finished.
            // Discovery is only over when a non-WAIT result is seen.
            String detail = result instanceof DiscoveryWaitResponse wait
                    ? String.valueOf(wait.count()) : result != null ? result.toString() : "null";
            log.debug("Discovery in progress: " + detail);
            scheduleAfter(DISCOVERY_POLL_INTERVAL_MS, this::discoveryPoll);
        }
    }

    private void startSweepPhase() {
        scanPhase = ScanPhase.CHANNEL_SWEEP;
        channelScanCurrent = 0;
        channelScanTotal = SettingsService.CHANNEL_PRESETS.size() - 1; // channels 1-24
        channelSweepChannel(1);
    }

    private void channelSweepChannel(int i) {
        if (state != TrackerState.SCANNING || scanPhase != ScanPhase.CHANNEL_SWEEP || !isConnected()) {
            scanFinished();
            return;
        }
        List<ChannelPreset> presets = SettingsService.CHANNEL_PRESETS;
        if (i >= presets.size()) {
            log.info("Channel sweep complete: " + discovered.size() + " tracker(s), restarting discovery");
            scanPhase = ScanPhase.DISCOVERY;
            notifyListeners();
            scheduleAfter(500, this::discoveryIteration);
            return;
        }
        final ChannelPreset preset = presets.get(i);
        if (state != TrackerState.SCANNING || scanPhase != ScanPhase.CHANNEL_SWEEP || !isConnected()) {
            scanFinished();
            return;
        }
        channelScanCurrent = i;
        notifyListeners();

        boolean ok = gs.switchChannel(preset.config());
        if (!ok) {
            log.warning("Failed to switch to " + preset.name());
            scheduleAfter(0, () -> channelSweepChannel(i + 1));
            return;
        }
        channelSweepPoll(i, preset, 0);
    }

    /** Poll R up to 4 times across ~2 seconds so slow trackers aren't missed. */
    private void channelSweepPoll(int i, ChannelPreset preset, int poll) {
        if (state != TrackerState.SCANNING || scanPhase != ScanPhase.CHANNEL_SWEEP || !isConnected()) {
            scanFinished();
            return;
        }
        if (poll >= 4) {
            scheduleAfter(0, () -> channelSweepChannel(i + 1));
            return;
        }
        Object result = gs.readRemote();
        if (result instanceof RemoteResponse remote) {
            occupiedChannels.add(i);
            mergeChannelHit(remote.remoteId(), remote.rssi(), preset);
        } else if (result instanceof RemoteUIDResponse uid) {
            occupiedChannels.add(i);
            mergeChannelHit(uid.remoteId(), uid.rssi(), preset);
        }
        scheduleAfter(500, () -> channelSweepPoll(i, preset, poll + 1));
    }

    /** Add/upgrade a sweep-found tracker into the discovered list (paired). */
    private void mergeChannelHit(String uid, int rssi, ChannelPreset preset) {
        Map<String, DiscoveredDevice> next = new LinkedHashMap<>(discovered);
        DiscoveredDevice existing = next.get(uid);
        if (existing != null && existing.isPaired()) {
            if (existing.rssi() == rssi) {
                return;
            }
            existing.setRssi(rssi);
        } else {
            // Discovery-found (unpaired) trackers upgrade to their real
            // tracking channel once heard on it during the sweep.
            next.put(uid, new DiscoveredDevice(uid, rssi, preset.config(),
                    preset.name(), true));
            log.info("Found " + uid + " on " + preset.name() + " (RSSI " + rssi + ")");
        }
        discovered = Collections.unmodifiableMap(next);
        notifyListeners();
    }

    // --------------------------------------------------------------- pairing / channel selection

    public void selectRemoteUID(String uid) {
        executor.execute(() -> {
            if (uid != null && !discovered.containsKey(uid)) {
                return;
            }
            selectedRemoteUID = uid;
            notifyListeners();

            if (uid != null && isConnected()) {
                stopPolling();
                DiscoveredDevice device = discovered.get(uid);

                if (device.isPaired()) {
                    switchToDevice(uid, device);
                } else if (device.hasChannel()) {
                    // Already allocated (e.g. PAIR failed earlier) - retry it.
                    pairAndTrack(uid);
                } else {
                    startChannelAllocation(uid);
                }
            } else if (uid == null && isConnected()) {
                stopPolling();
                tracker.resetRemoteTracking();
                gs.switchChannel(LoraConfig.DISCOVERY);
                transition(TrackerState.IDLE);
            }
            notifyListeners();
        });
    }

    private void switchToDevice(String uid, DiscoveredDevice device) {
        if (device.trackingConfig() == null) {
            log.error("Paired device " + uid + " has no channel, re-pairing");
            pairAndTrack(uid);
            return;
        }
        log.info("Switching to " + device.channelName() + " for " + uid + " (found on channel)");
        boolean ok = gs.switchChannel(device.trackingConfig());
        if (!ok) {
            log.error("Channel switch failed for " + uid);
            transition(TrackerState.IDLE);
            notifyListeners();
            return;
        }
        transition(TrackerState.TRACKING);
        startTrackingLoop();
    }

    // --------------------------------------------------------------- channel allocation

    /**
     * Cooperative free-channel audit: walk tracking channels from the
     * round-robin hint, skip channels that recently showed activity or are
     * already reserved, and dwell each candidate for ~2s. The first channel
     * that stays silent the whole dwell is reserved and PAIR'd to the device.
     * Runs in cooperative steps on the executor so the UI never blocks.
     */
    private void startChannelAllocation(String uid) {
        if (isScanning()) {
            scanFinished();
        }
        DiscoveredDevice device = discovered.get(uid);
        if (device == null || device.isPaired() || device.hasChannel() || !isConnected()) {
            return;
        }
        allocationError = null;
        allocationUid = uid;
        allocationToken++;
        allocationStep = 0;
        log.info("Auditing a free tracking channel for " + uid);
        notifyListeners();
        auditStep();
    }

    private boolean allocationActive(String uid) {
        return allocationUid != null && allocationUid.equals(uid)
                && uid.equals(selectedRemoteUID) && isConnected();
    }

    private void auditStep() {
        String uid = allocationUid;
        long token = allocationToken;
        if (!allocationActive(uid) || token != allocationToken) {
            abortAllocation();
            return;
        }
        if (allocationStep >= MAX_CHANNELS) {
            allocationError = "No free channel for " + uid
                    + "; device left unpaired - restart the scan and retry when a channel is clear";
            log.warning(allocationError);
            allocationUid = null;
            gs.switchChannel(LoraConfig.DISCOVERY);
            transition(TrackerState.IDLE);
            notifyListeners();
            return;
        }
        int chIndex = ((nextChannelIndex - 1 + allocationStep) % MAX_CHANNELS) + 1;
        allocationStep++;
        ChannelPreset preset = SettingsService.CHANNEL_PRESETS.get(chIndex);
        if (occupiedChannels.contains(chIndex) || reservedChannels.containsKey(chIndex)) {
            scheduleAfter(0, this::auditStep);
            return;
        }
        log.info("Probing " + preset.name() + " for a free channel");
        auditProbeChannel(chIndex, preset, 0);
    }

    private void auditProbeChannel(int chIndex, ChannelPreset preset, int poll) {
        String uid = allocationUid;
        long token = allocationToken;
        if (!allocationActive(uid) || token != allocationToken) {
            abortAllocation();
            return;
        }
        if (poll == 0) {
            boolean ok = gs.switchChannel(preset.config());
            if (!ok) {
                log.warning("Failed to switch to " + preset.name() + ", treating as busy");
                occupiedChannels.add(chIndex);
                scheduleAfter(0, this::auditStep);
                return;
            }
            gs.resetRemoteBaseline();
        }
        if (poll >= AUDIT_POLLS_PER_CHANNEL) {
            allocateChannel(chIndex, preset);
            return;
        }
        Object result = gs.readRemote();
        if (result instanceof RemoteResponse || result instanceof RemoteUIDResponse) {
            occupiedChannels.add(chIndex);
            log.info("Activity on " + preset.name() + " - trying the next channel");
            scheduleAfter(0, this::auditStep);
            return;
        }
        scheduleAfter(500, () -> auditProbeChannel(chIndex, preset, poll + 1));
    }

    private void allocateChannel(int chIndex, ChannelPreset preset) {
        String uid = allocationUid;
        long token = allocationToken;
        DiscoveredDevice device = uid != null ? discovered.get(uid) : null;
        if (!allocationActive(uid) || token != allocationToken || device == null) {
            abortAllocation();
            return;
        }
        allocationUid = null;
        reservedChannels.put(chIndex, uid);
        nextChannelIndex = (chIndex % MAX_CHANNELS) + 1;
        device.setTrackingChannel(preset.config(), preset.name());
        log.info("Reserved " + preset.name() + " for " + uid);
        notifyListeners();
        pairAndTrack(uid);
    }

    private void pairAndTrack(String uid) {
        DiscoveredDevice device = discovered.get(uid);
        if (!isConnected() || device == null || !device.hasChannel()) {
            abortAllocation();
            return;
        }
        transition(TrackerState.PAIRING);
        gs.switchChannel(LoraConfig.DISCOVERY);
        boolean ok = gs.pair(uid, device.trackingConfig());
        if (!ok) {
            log.error("PAIR command rejected for " + uid + ", releasing the reserved channel");
            releaseReservation(uid);
            allocationError = "PAIR rejected for " + uid + "; channel released";
            transition(TrackerState.IDLE);
            notifyListeners();
            return;
        }
        log.info("PAIR sent to " + uid + ", waiting for ACK...");
        gs.resetRemoteBaseline();
        startTrackingLoop();
    }

    /** Drop the reservation, rewind the hint, and forget the channel so a retry re-audits. */
    private void releaseReservation(String uid) {
        Integer chIndex = null;
        for (Map.Entry<Integer, String> e : reservedChannels.entrySet()) {
            if (e.getValue().equals(uid)) {
                chIndex = e.getKey();
                break;
            }
        }
        if (chIndex != null) {
            reservedChannels.remove(chIndex);
            // Reuse the just-released channel on the next retry (it is
            // proven free and brand new).
            nextChannelIndex = chIndex;
        }
        DiscoveredDevice device = discovered.get(uid);
        if (device != null) {
            device.clearTrackingChannel();
        }
    }

    private void abortAllocation() {
        allocationUid = null;
        TrackerState s = state;
        if (s != TrackerState.TRACKING && s != TrackerState.PAIRING && isConnected()) {
            gs.switchChannel(LoraConfig.DISCOVERY);
            transition(TrackerState.IDLE);
        }
        notifyListeners();
    }

    /** Test seam: pretend the given tracking channel showed radio activity. */
    void markChannelOccupiedForTest(int chIndex) {
        executor.execute(() -> {
            occupiedChannels.add(chIndex);
            notifyListeners();
        });
    }

    // --------------------------------------------------------------- tracking loop

    /**
     * Cooperative R/L ping-pong: each step schedules the next on the executor
     * after 1 s, so the executor remains free for user actions between steps.
     */
    private void startTrackingLoop() {
        stopPolling();
        pollActive = true;
        if (uiRefreshTimer != null) {
            uiRefreshTimer.cancel(false);
        }
        uiRefreshTimer = scheduler.scheduleAtFixedRate(this::notifyListeners,
                UI_REFRESH_INTERVAL_MS, UI_REFRESH_INTERVAL_MS, TimeUnit.MILLISECONDS);
        executor.execute(this::trackingStepRemote);
    }

    private void trackingStepRemote() {
        if (!pollActive || !isConnected()
                || (state != TrackerState.PAIRING && state != TrackerState.TRACKING)) {
            return;
        }
        pollRemote();
        scheduleAfter(UI_REFRESH_INTERVAL_MS, this::trackingStepLocal);
    }

    private void trackingStepLocal() {
        if (!pollActive) {
            return;
        }
        pollLocal();
        scheduleAfter(UI_REFRESH_INTERVAL_MS, this::trackingStepRemote);
    }

    private void pollRemote() {
        Object result = gs.readRemote();
        if (result == null) {
            return; // timeout or stale - nothing new
        }

        if (state == TrackerState.PAIRING) {
            // Any fresh packet during pairing means the tracker received our
            // PAIR and is now transmitting on the tracking channel.
            if (result instanceof PairAckResponse ack) {
                log.info("PAIR ACK from " + ack.remoteId());
                markPaired(ack.remoteId());
                transition(TrackerState.TRACKING);
            } else if (result instanceof RemoteResponse remote) {
                mergeDevice(remote.remoteId(), remote.rssi());
                if (selectedRemoteUID == null || remote.remoteId().equals(selectedRemoteUID)) {
                    tracker.updateRemote(remote);
                    markPaired(remote.remoteId());
                    transition(TrackerState.TRACKING);
                }
            } else if (result instanceof RemoteUIDResponse uid) {
                mergeDevice(uid.remoteId(), uid.rssi());
                if (selectedRemoteUID == null || uid.remoteId().equals(selectedRemoteUID)) {
                    tracker.updateRemoteUid(uid);
                    markPaired(uid.remoteId());
                    transition(TrackerState.TRACKING);
                }
            }
            notifyListeners();
            return;
        }

        // Steady-state tracking
        if (result instanceof RemoteResponse remote) {
            mergeDevice(remote.remoteId(), remote.rssi());
            if (selectedRemoteUID == null || remote.remoteId().equals(selectedRemoteUID)) {
                tracker.updateRemote(remote);
            }
        } else if (result instanceof RemoteUIDResponse uid) {
            mergeDevice(uid.remoteId(), uid.rssi());
            if (selectedRemoteUID == null || uid.remoteId().equals(selectedRemoteUID)) {
                tracker.updateRemoteUid(uid);
            }
        } else if (result instanceof VoltageResponse voltage) {
            log.info("Voltage from " + voltage.remoteId() + ": " + voltage.millivolts() + " mV");
        }

        notifyListeners();
    }

    private void markPaired(String remoteId) {
        Map<String, DiscoveredDevice> next = new LinkedHashMap<>(discovered);
        DiscoveredDevice d = next.get(remoteId);
        if (d != null) {
            d.setPaired(true);
            discovered = Collections.unmodifiableMap(next);
        }
    }

    private void pollLocal() {
        Object result = gs.readLocal();
        if (result instanceof LocalResponse local) {
            tracker.updateLocal(local);
            notifyListeners();
        }
    }

    private void stopPolling() {
        pollActive = false;
        if (uiRefreshTimer != null) {
            uiRefreshTimer.cancel(false);
            uiRefreshTimer = null;
        }
    }

    // --------------------------------------------------------------- settings

    public boolean uploadSettings() {
        final boolean[] result = new boolean[1];
        runAndAwait(() -> result[0] = settings.uploadToDevice());
        return result[0];
    }

    public void factoryReset() {
        executor.execute(gs::factoryReset);
    }

    public void applyChannelPreset(ChannelPreset preset) {
        executor.execute(() -> {
            settings.applyChannelPreset(preset);
            notifyListeners();
        });
    }

    // --------------------------------------------------------------- terminal / misc

    public void selectPort(String port) {
        executor.execute(() -> {
            selectedPort = port;
            notifyListeners();
        });
    }

    public void requestConnect() {
        executor.execute(this::connect);
    }

    public void requestDisconnect() {
        executor.execute(this::disconnect);
    }

    public String sendRawCommand(String command) {
        final String[] result = new String[1];
        runAndAwait(() -> result[0] = gs.sendRawString(command));
        return result[0];
    }

    /** Fire a raw command without blocking the caller (terminal use). */
    public void sendRawCommandAsync(String command) {
        executor.execute(() -> gs.sendRawString(command));
    }

    public void requestVoltage(String uid) {
        executor.execute(() -> {
            if (isConnected()) {
                gs.transmitRaw("&" + uid + "V");
            }
        });
    }

    // --------------------------------------------------------------- internals

    private void transition(TrackerState newState) {
        if (state == newState) {
            return;
        }
        String from = state.name();
        state = newState;
        log.state(from, newState.name());
        notifyListeners();
    }

    private void handleDisconnection() {
        connectInProgress = false;
        stopPolling();
        tracker.resetRemoteTracking();
        transition(TrackerState.DISCONNECTED);
    }

    private void scheduleAfter(long ms, Runnable task) {
        scheduler.schedule(() -> executor.execute(task), ms, TimeUnit.MILLISECONDS);
    }

    /** Run a task on the executor and block until it completes (for UI callers). */
    private void runAndAwait(Runnable task) {
        try {
            executor.submit(task).get(15, TimeUnit.SECONDS);
        } catch (Exception e) {
            log.error("Executor task failed: " + e.getMessage());
        }
    }

    public void dispose() {
        executor.execute(this::stopPolling);
        if (portScanTimer != null) {
            portScanTimer.cancel(false);
        }
        if (uiRefreshTimer != null) {
            uiRefreshTimer.cancel(false);
        }
        executor.execute(gs::dispose);
        executor.shutdown();
        scheduler.shutdownNow();
        log.dispose();
    }

    // --------------------------------------------------------------- helpers

    private static ThreadFactory daemonThreadFactory(String prefix) {
        return r -> {
            Thread t = new Thread(r, prefix);
            t.setDaemon(true);
            return t;
        };
    }

    private static ExecutorService daemonExecutor() {
        return Executors.newSingleThreadExecutor(daemonThreadFactory("tracker-state"));
    }

    private static ScheduledExecutorService daemonScheduler() {
        return Executors.newScheduledThreadPool(1, daemonThreadFactory("tracker-timer"));
    }
}