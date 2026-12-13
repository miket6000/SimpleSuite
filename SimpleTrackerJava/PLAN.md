# SimpleTracker Java Migration Plan

Port the Flutter ground-station app (`SimpleTracker/`) to Java so it can be
deployed on Windows, Linux, macOS, and Android without the Flutter toolchain.

## Scope decisions

- **iOS is dropped.** Java has no runtime on Apple platforms. The existing
  Flutter app remains the only Apple option.
- **Desktop UI:** JavaFX 21 on Windows / Linux / macOS, sharing a
  platform-agnostic **`core`** Java module with Android.
- **Map:** custom slippy-map JavaFX component mirroring `flutter_map`
  (OSM/ArcGIS tiles, disk tile cache, markers, compass overlays, no rotation).
- **Android (Phase 9, optional):** native Android app reusing `core`. The UI
  layer cannot be shared with JavaFX, so Android gets its own thin shell.
- **Build:** Gradle (wrapper) with two modules: `core` and `desktop`.
- **Distributions:** `jpackage` — Windows MSI/EXE, Linux deb/rpm, macOS DMG.

## Reference sources

- Original Flutter app: `SimpleTracker/lib/` (logic, models, services, provider)
  and `docs/COMMUNICATION_SPEC_V2.md` in the SimpleTracker (firmware)
  repo — the v2 binary protocol (the v1 ASCII spec copies in this repo
  are superseded).
- Faithful TypeScript port with tests: `SimpleTrackerWeb/src/`
  (`logic/*.test.ts` are the behavioral spec for the Java port).
- Real serial capture for replay tests: `SimpleTracker/tracker_2026-03-16_20-49-30.log`.
- Screenshots for UI fidelity: `SimpleTracker/docs/*.png`.

## Target layout

```
SimpleTrackerJava/
├── PLAN.md
├── README.md
├── settings.gradle.kts
├── build.gradle.kts
├── gradle/libs.versions.toml
├── core/                     # Pure Java 17+, NO JavaFX/AWT/desktop deps
│   ├── build.gradle.kts
│   └── src/{main,test}/java
│       └── dev/simpletracker/{model,logic,service,state,platform}
└── desktop/                  # JavaFX app, depends on :core
    ├── build.gradle.kts
    └── src/main/java/dev/simpletracker/desktop/
        ├── App.java
        └── ui/              # views + custom map
```

## Module split

### `core` (pure, Android-compatible)

| Package | Source (Flutter) | Contents |
|---|---|---|
| `model` | `models/*.dart` | `GpsFix`, `LoraConfig`, `DiscoveredDevice`, `ChannelScanHit`, `TelemetryModel`, `TrackerData` response classes, `TrackerState`, `Setting` |
| `logic` | `logic/*.dart` | `GpsParser`, `SerialHandler`, `SerialCommandQueue`, `TelemetryTracker`, `GeoTools` |
| `service` | `services/*.dart` | `GroundStationService`, `LoggingService`, `SettingsService` + `channelPresets`/option maps |
| `state` | `providers/tracker_provider.dart` | `TrackerProvider` state machine |
| `platform` | `services/serial_transport.dart` | `SerialTransport`, `PlatformPaths`, `UriLauncher` seams |

### `desktop` (JavaFX)

- 4-tab dark-themed shell (Overview, Map, Channel Scan, Serial Connection).
- Views mirroring `screens/*.dart` + widgets: `DataTile`, `StatusBar`,
  `StatusIndicator`, `SettingRow`, terminal log display, QR pane.
- Custom `SlippyMapPane` + overlays (compass `CustomPainter` equivalent,
  bearing/distance/info boxes, recenter buttons, layer selector).
- ZXing QR generation; `Desktop.getDesktop().browse()` for maps link.

## Key porting mappings

| Flutter | Java |
|---|---|
| `async`/`await`, `Completer`, `Future` | `CompletableFuture` (+ `orTimeout`, mirrors 5 s queue timeouts) |
| `ChangeNotifier`/`notifyListeners()` | `PropertyChangeSupport` + `Platform.runLater` |
| `Timer.periodic` | `ScheduledExecutorService` |
| `_trackingLoop()` while-loop | single-thread executor worker loop, `volatile` flags + guarded sleeps |
| `flutter_libserialport` (desktop) | jSerialComm 2.x (VID/PID 0xcafe:0x4000 detection) |
| `usb_serial` (Android) | usb-serial-for-android |
| `flutter_map` + cache providers | custom slippy map + `java.net.http.HttpClient` disk cache (30-day stale) |
| `qr_flutter` + `url_launcher` | ZXing + `Desktop.getDesktop().browse()` |
| `path_provider`, `intl` | `PlatformPaths` + `java.time.format` |
| `ThemeData.dark` | JavaFX CSS dark stylesheet |

## Threading contract

- **FX thread**: all UI.
- **State-machine executor**: one single-thread executor owns all
  `TrackerProvider` / `GroundStationService` work and polling loops.
- **Serial read thread**: jSerialComm's own thread feeds a line-buffer
  (port of `_forwardData`'s 50 ms flush logic); parsed lines are queued to the
  state-machine executor.
- Notifications leave the executor via `Platform.runLater`; never block the
  FX thread.

## Serial protocol notes (V2 spec §4; the v1 ASCII spec copies in this repo are superseded)

- `\n`-terminated ASCII commands; responses have no trailing newline.
- 115200 baud, 8N1. `UID`, `SCAN`, `D`, `PAIR`, `T`, `R`, `L`, `C`,
  `SET/GET <label>`, `REBOOT`, `FACTORY`.
- Device identification: VID 0xcafe, PID 0x4000, or product contains
  "SimpleTracker".
- `R` responses deduplicated via `_lastRawRemote` baseline; reset on channel
  switch / pairing.

## Test strategy

- JUnit 5 in `core`. Port every `SimpleTrackerWeb/src/logic/*.test.ts` case.
- Replay real capture lines from `tracker_2026-03-16_20-49-30.log` through
  `GpsParser`/`SerialHandler`.
- Fake `SerialTransport` for service/state-machine integration tests.

## Phased implementation

1. Toolchain: Temurin JDK 21 + Gradle wrapper.
2. Scaffold `core` + `desktop`, JUnit wired.
3. Models + `logic` pure classes (`GeoTools`, `GpsParser`, `SerialHandler`) + tests.
4. `SerialCommandQueue` + `GroundStationService` / `LoggingService` /
   `SettingsService` + `SerialTransport` (jSerialComm desktop impl).
5. `TelemetryTracker` + `TrackerProvider` state machine (thread model, auto-connect,
   port scanner, tracking loop).
6. JavaFX UI: dark 4-tab shell, Overview, Terminal, Channel Scan, status bar.
7. Custom slippy map + tile cache + overlays + QR + URL launcher.
8. Packaging: `jpackage` Windows/Linux.
9. Android (optional): app importing `:core`, usb-serial-for-android, osmdroid.
10. End-to-end validation: replay logs, field test on both OSes.

## Risks / trade-offs

- Android UI not code-shared — only `core` logic is shared.
- JavaFX bundles are heavier (~60–90 MB) than Flutter; `jpackage` bundles a JRE.
- Map/overlay visual fidelity needs iteration against `docs/*.png` screenshots.