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
  (6 s window), telemetry tiles (fix, altitude, distance, bearing, RSSI, packet
  age, online status).
- **Map** - custom slippy-map (OSM / Satellite / Terrain layers, fractional
  zoom, pan/zoom, local & tracker markers, distance/bearing overlay), disk-tile
  cache with a 30-day stale policy, seamless layer switching (previous imagery
  stays visible while new tiles load), QR link to the tracker position +
  "Open in Browser".
- **Settings** - channel preset dropdown, per-setting rows (spread factor,
  bandwidth, coding rate, power, mode dropdowns; raw frequency / over-current
  / preamble fields), unsaved-change highlighting, upload-to-device
  (volatile in v2 — the device has no settings persistence yet).
- **Serial Connection** - live log terminal (DBG frames stream here after
  DEBUG_MODE) and file logging under `~/.simpletracker/logs`.

## Serial protocol

Implements `docs/COMMUNICATION_SPEC_V2.md`: the binary v2 USB protocol over
115200 8N1 USB CDC (VID `0xcafe` / PID `0x4000`). Frames are
`A5 5A | type | len u16 | seq u16 | payload | CRC16-CCITT-FALSE (LE)`;
commands are one-in-flight with a 5 s response budget, and async `EVT_*`
frames (discovery, pair status, telemetry, offline, voltage, overflow,
local fix) stream independently of the command SEQ. The v1 ASCII command
protocol (`UID SCAN D PAIR ...`) is retired.

## Tests

- Unit tests cover the V2 codec (`V2FrameCodec`/`V2Crc`/`GpsPacketCodec`,
  spec Appendix A vectors), the session (`HELLO` gating, 5 s budget,
  `RSP_ERR` mapping, event-counter dispatch), the provider state machine
  (connect, discover, subscribe, pair-timeout, telemetry, offline) and the
  settings load/upload paths — all against a scripted byte-raw fake device.
- `TrackerProvider` integration tests drive a scripted fake v2 device
  through connect, discovery, pairing and tracking.

## Threading

- **FX thread** - all UI.
- **State-machine executor** - single thread owns all provider work; event
  callbacks from the session are marshalled onto it.
- **Serial read thread** - jSerialComm's thread hands raw bytes to the
  session, which frames them on its own executor (V2 framing + CRC).