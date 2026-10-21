# SimpleTracker (Java)

Java desktop reimplementation of the SimpleTracker GPS tracker ground station
(originally a Flutter app). Shares a platform-agnostic core with an optional
native Android app later, and runs as a self-contained JavaFX desktop
application on Windows, Linux and macOS.

## Layout

| Module   | Role                                                            |
|----------|-----------------------------------------------------------------|
| `core`   | Pure Java (no JavaFX/AWT): models, serial protocol, state machine, services. Android-compatible. |
| `desktop`| JavaFX UI: 4-tab dark shell, custom slippy map, terminal, channel scan. |

## Requirements

- JDK 21 (or newer)
- A ground station on a serial/USB port (VID `0xcafe` / PID `0x4000`,
  autodetected when exactly one is present)

## Build & test

```sh
./gradlew build          # compile + run all tests (core has 40+ tests)
```

## Run

```sh
./gradlew :desktop:run
```

## Package (self-contained app image)

```sh
./gradlew :desktop:jpackageImage
# -> desktop/build/jpackage/SimpleTracker/bin/SimpleTracker
```

Uses `jpackage` with only the JavaFX modular jars (no deb/rpm tooling needed).
For an installer (`deb`/`rpm` on Linux, MSI on Windows) run `jpackage` again
with `--type deb|msi` from the produced app image on a machine with the
matching tools.

## Features

- **Overview** - ground-station connect/disconnect, live device discovery
  (`SCAN`/`D`), telemetry tiles (fix, altitude, distance, bearing, RSSI, packet
  age, online status).
- **Map** - custom slippy-map (OSM / Satellite / Terrain layers, fractional
  zoom, pan/zoom, local & tracker markers, distance/bearing overlay), disk-tile
  cache with a 30-day stale policy, seamless layer switching (previous imagery
  stays visible while new tiles load), QR link to the tracker position +
  "Open in Browser".
- **Channel Scan** - sweeps the 24 channel presets, lists hits by RSSI, and
  lets you adopt a tracker straight into tracking.
- **Settings** - channel preset dropdown, per-setting rows (spread factor,
  bandwidth, coding rate, power, mode dropdowns; raw frequency / over-current
  / preamble fields), unsaved-change highlighting, upload-to-device and
  factory reset.
- **Serial Connection** - live log terminal with command entry (command
  history via arrow keys) and file logging under `~/.simpletracker/logs`.

## Serial protocol

Implements `docs/COMMUNICATION_SPEC.md`: 115200 8N1, `\n`-terminated
commands (`UID SCAN D PAIR C R L GET/SET REBOOT FACTORY`), 5 s command
timeout, deduped `R` polls, cooperative 1 s tracking loop.

## Tests

- Unit tests mirror the TypeScript port (`SimpleTrackerWeb/src/logic`) with
  one deliberate divergence: `TelemetryTracker` keeps telemetry `null` until a
  remote ID is seen (Flutter behavior).
- `TrackerProvider` integration tests drive a scripted fake serial device
  through connect, discovery, pairing, tracking and channel scan.
- `TrackerReplayTest` replays a real capture
  (`../SimpleTracker/tracker_2026-03-16_20-49-30.log`) and verifies the Java
  state machine reproduces the same auto-connect/discovery/pair/track session.

## Threading

- **FX thread** - all UI.
- **State-machine executor** - single thread owns all provider/serial work;
  long poll loops are cooperative (each step re-schedules itself).
- **Serial read thread** - jSerialComm's thread feeds a 50 ms-flush line
  buffer; parsed responses are dispatched back to the executor.