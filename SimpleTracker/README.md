# SimpleTracker (Flutter ground station)

Flutter desktop/Android app for the SimpleTracker rocketry tracker (STM32
firmware, VID 0xCafe / PID 0x4000). **V2 binary protocol** (USB CDC): frame
format, opcodes and events per the live V2 spec (`docs/COMMUNICATION_SPEC_V2.md`
in the firmware repo); the `COMMUNICATION_SPEC.md` copies in this repo are the
superseded v1 spec, kept for history. This port was implemented against the
gate-approved Java reference in `../SimpleTrackerJava`; see `PORT_PLAN.md`
for the phase/gate record.

## Requirements

- Flutter SDK 3.50.3 stable (Dart 3.14)
- Linux desktop build: cmake, ninja, clang, libgtk-3-dev (Android Studio +
  SDK for the Android target)

## Build & run

```sh
flutter pub get
flutter run -d linux          # desktop (windows/macos targets kept)
flutter build linux
flutter build apk             # Android (usb_serial path)
flutter build apk --release --split-per-abi   # phone install (arm64 ≈ 18 MB)
```

**Port status (2026-12-16): functionally complete and user-verified on
device** — protocol stack, services, UI parity, bench-passed hardware
sessions, live OTG USB from a phone, and on-device fixes for the map
overlay crash, connect-path logging stall and tile-text overflow
(`PORT_PLAN.md` has the full phase/gate record).

### Android setup (once per machine)

The Android SDK pieces this project pins (compileSdk/targetSdk 36, NDK
28.2.13676358 for Flutter 3.50.3) are installed by
`utils/install-android-sdk.sh` (run with sudo; idempotent; prefers a
system OpenJDK). Point Flutter at them once:

```sh
sudo ./utils/install-android-sdk.sh
sudo chown -R $USER /opt/android-sdk   # lets Gradle self-provision extras
flutter config --android-sdk /opt/android-sdk --jdk-dir /usr/lib/jvm/java-21-openjdk-amd64
flutter build apk --debug
```

Notes: `usb_serial` must stay ≥ 0.6.0 (0.5.2's gradle script uses the
removed `jcenter()` repository); `flutter_libserialport` is vendored
under `third_party/` with its unused Android platform dropped (the app
uses `usb_serial` on Android) — desktop builds are unchanged.

## Features

- **Overview**: connection section (port dropdown, connect/disconnect),
  discovery scan (Start/Stop, live device list with PAIRED/NEW badges,
  CH/RSSI meta, Track buttons) and a **customizable telemetry tile
  grid** — 12 Java-parity default tiles plus 7 optional tiles recovering
  the removed status bar's info (Connection, GS UID, Remote UID, Local
  Fix, Local Lat/Lon/Alt). Drag to move (hold ~0.2 s on touch), drag the
  corner grip to resize, remove via × or select + X/Delete, add/remove
  tiles, 1–8 columns; the layout persists in `overview-layout.properties`
  under the app-support directory.
- **Map**: live tracker + ground-station markers over OSM / ArcGIS
  satellite / terrain layers with a 30-day offline tile cache,
  distance/bearing overlays, Remote/Local center buttons,
  auto-center once on the first fix, and a "Tracking Link" QR panel that
  opens the tracker position in the browser.
- **Settings**: channel presets (25 × 200 kHz from 434 MHz, SF10/BW62.5),
  device settings loaded via one-shot SETTINGS_GET, modified rows uploaded
  via SETTINGS_SET (volatile — no persistence in v2), "unsaved" badges,
  factory reset correctly disabled in v2.
- **Serial Connection**: terminal log of all frames/events (SERIAL/DBG
  lines), display-only Clear, log files under the documents directory.
- Navigation is a bottom TabBar (Overview | Map | Settings | Serial) —
  the old status bar and title bar were removed to free screen estate in
  the field; Android runs sticky-immersive fullscreen.

## Protocol behaviour (v2)

- Connect: HELLO (caps + GS uid) → INFO → SUBS_READ → caps-gated
  `SUBSCRIBE uid=0 flags=2` LOCAL_FIX_STREAM → SETTINGS_GET → re-subscribe
  of the previously tracked device (AUTO_PAIR replays server-side).
- Discovery: one DISCOVER window (6 s), devices stream as EVT_DISCOVERED,
  EVT_DISCOVERY_DONE closes the window. No polling anywhere.
- Pairing: SUBSCRIBE AUTO_PAIR on the device uid; EVT_PAIR_STATUS (or the
  first EVT_TELEMETRY) completes PAIRING → TRACKING; a 30 s VOLTAGE_REQ
  timer runs while tracking.
- Offline: EVT_OFFLINE (device-side 10 s silence) marks the row stale;
  EVT_OVERFLOW is logged as a resync cue.
- Commands are one-in-flight by call discipline (every call site awaits);
  responses are SEQ-correlated with a 5 s budget.

## Threading model

Dart is single-threaded: serial bytes are delivered synchronously into the
frame decoder, device events render in the provider with per-event
try/catch, ops are async futures keyed by SEQ (5 s budget, one-in-flight
per command). UI updates flow through ChangeNotifier notifications plus a
1 Hz refresh tick (packet-age updates when the device event cadence stalls).

## Tests

```sh
flutter test                    # 65 tests (protocol, services, provider, layout)
```

Hardware bench (real USB units, two devices on the bench):

```sh
flutter build linux --debug    # the bench needs bundle/lib/libserialport.so
LD_LIBRARY_PATH=$PWD/build/linux/x64/debug/bundle/lib \
SIMPLETRACKER_BENCH=1 \
SIMPLETRACKER_HUB=1-1.2 \
SIMPLETRACKER_PORT=/dev/serial/by-id/<gs-unit> \
flutter test test/bench_v2_test.dart
```

`SIMPLETRACKER_HUB` is the switched-hub location (per `uhubctl -l`) whose
ports 1 and 2 hold the two units — the bench power-cycles both first,
because a completed pair leaves the GS paired and the remote in tracker
mode (volatile settings persist until power cycle). The pair/voltage legs
retry around the known immediate-reply lossiness; GPS-fix observations are
recorded but not required (sky view).

The bench drives connect → caps check → discover → AUTO_PAIR pair →
telemetry → local-fix → voltage → settings → 10 s soak → clean disconnect
against the real serial stack and prints a transcript.
