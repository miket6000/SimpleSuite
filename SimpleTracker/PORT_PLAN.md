# Flutter V2 Port Plan — SimpleTracker (Dart) ← SimpleTrackerJava (reference)

Status: **PORT COMPLETE — G5 final gate ACCEPTED 2026-12-16 (accept with notes)** — P0–P5 all gate-approved; G5 closed with a PASSING hardware bench (2026-12-15), live OTG USB confirmed, and on-device fixes user-verified on the Samsung A34 (2026-12-16): map renders with both overlays, layer dropdown tappable, tile text scales, drag + resize work. Final gate review: protocol byte-for-byte identical to the Java reference, no blockers/majors; minors fixed (DTR/RTS error surfaced, stale version comment, analyzer baseline 16 all-deprecated); backlogged (desktop partial-write drain, pair watchdog, Android transport failure-mode tests). README v2 section current.
Source of truth for behaviour: `SimpleTrackerJava/` (gate-approved V2 app, tag
`protocol-v2-app`, plus `c15bbe9` overview customisation) and the live V2 spec
`/home/mike/Projects/SimpleTracker/docs/COMMUNICATION_SPEC_V2.md`.
Target: `SimpleTracker/lib` (this directory).

## Approved scope decisions (2026-12-15)

| # | Decision |
|---|---|
| D1 | **Channel Scan tab removed.** Java's Overview discovery scan (Start Scan → device list with CH/RSSI/Track buttons, server-side channel assignment) is the upgraded replacement the Flutter app follows. The old per-channel sweep has no v2 opcode; recorded as a backlog item. |
| D2 | **Functional UI parity.** Every Java capability present in Flutter, Flutter-native widgets/idioms; no pixel-level JavaFX replication. |
| D3 | **Android stays in scope** (raw-byte v2 over `usb_serial`), alongside Linux/Windows/macOS desktop (`flutter_libserialport`). Web target remains unsupported (the desktop conditional-import fallback URI is dangling; web cannot build due to `dart:io` anyway). |
| D4 | **Service surface = only ops the app drives:** HELLO, INFO, DISCOVER, DISCOVER_CANCEL, SUBSCRIBE, UNSUBSCRIBE, SUBS_READ, VOLTAGE_REQ, SETTINGS_GET, SETTINGS_SET. Skipped (as Java UI does): radioConfig/radioRead, pairDirect, reboot, debugMode, SEND_AIR, SETTINGS_SAVE/RELOAD, FACTORY. |

## Difference summary driving the plan

- Protocol: v1 ASCII lines (last-command parsing, polling R/L/D loops, no CRC)
  → V2 binary frames `A5 5A 02 | type | SEQ | LEN | payload | CRC16-CCITT-FALSE`,
  streaming resync decoder, SEQ-correlated responses (5 s budget), opcode-typed
  events, caps bits, 19-byte packed GpsPacket decode.
- Serial: raw bytes (no line framing), **explicit DTR/RTS after open**
  (firmware gates TX on DTR), PORT_DISCONNECTED once-latch, flushInputBuffer.
- Radio defaults: discovery 434 MHz SF9 **BW62.5** (enum 3); 25 presets at
  SF10/BW62.5; LoraConfig gains codingRate + txPower.
- State: event-driven (EVT_* dispatch, EVT_OFFLINE 10 s budget,
  pair-status 8 s budget + first-telemetry-confirms-pair, unsubscribe-before-null,
  no re-HELLO wedge, telemetry renders only for selected uid, connect sequence
  = HELLO → INFO → SUBS_READ → caps-gated uid=0 LOCAL_FIX_STREAM subscribe →
  settings load → re-subscribe previous tracker).
- UI gaps to close: 12 tile types (+Satellites, +Packet Age, +Remote Online),
  editable/draggable/resizable persisted tile grid, device sidebar with
  PAIRED/NEW badges + Track buttons, Settings tab enabled (factory reset
  correctly disabled in v2), serial terminal raw input removed (DBG streaming),
  status bar GS Port/GS UID fields, map QR panel + open-in-browser +
  auto-center-once + center buttons.
- Tests: Flutter has zero; the Java reference's **47 `@Test` methods across 8
  files** (TileLayout 9, TrackerProviderV2 7, GeoUtils 7, TileLayoutStore 6,
  V2FrameCodec 6, GpsPacketCodec 5, V2Session 4, SettingsServiceV2 3) are
  ported as gate evidence. There is no dedicated Java `V2EventsTest` (event
  decode is exercised via the session/provider flows), so the Dart port adds
  new V2Events length-guard/unknown-id tests on top.

## Phases and gates

Each gate is reviewed by a **critical subagent** that must independently verify
evidence against the Java reference and/or the V2 spec, and return
**GO / NO-GO** (blocking findings fixed before the next phase starts).

### Phase 0 — Environment & baseline (gate G0)
- Install Flutter SDK 3.50.3 stable (Linux x64), apt deps: cmake, ninja, clang,
  libgtk-3-dev (user-run).
- `flutter pub get` (94 lock entries), `flutter analyze` baseline, `flutter build linux`,
  the built bundle binary executes (headless session has no X display, so the
  launch check is "binary runs and fails only at GTK display init"; the visual
  smoke run happens at Phase 5). v1 app behaviour untouched by Phase 0.
- Dead-file cleanup deferred to later phases (nothing removed in Phase 0).
- **G0 exit:** toolchain installed, pub get + analyze clean (or annotated
  baseline), linux build succeeds, app launches.

### Phase 1 — V2 core in Dart (gate G1)
- `lib/logic/v2/`: `v2_protocol.dart` (constants), `v2_crc.dart`
  (CRC16-CCITT-FALSE, nibble table), `v2_frame_codec.dart` (encoder + streaming
  decoder, resync, drops counter), `v2_session.dart` (SEQ, 5 s budget,
  event/debug/malformed listeners, markDisconnected fails pending),
  `gps_packet_codec.dart` (19 B packed decode, spec §10), `v2_events.dart`
  (EVT_* decode with exact length guards).
- Tests ported from Java core: spec Appendix A vectors byte-exact, split
  feeds, corrupt-CRC resync, oversized LEN, oversized payload reject, session
  HELLO parse/timeout/RSP_ERR/EVT-counter, GpsPacket N/S/E/W/no-fix/time.
- **G1 exit:** critical agent diffs each file against the Java class and spec
  §3–§7/§10, independently recomputes CRC vectors; `flutter test` green.

### Phase 2 — Transport & services (gate G2)
- `lib/services/serial_transport.dart` rewritten: raw byte delivery (no line
  framing), DTR/RTS assert after open, PORT_DISCONNECTED once-latch, flushInputBuffer,
  SimpleTracker device detection (VID 0xcafe/PID 0x4000); Android
  (`usb_serial`) + desktop (`flutter_libserialport`) impls kept.
- `lib/services/ground_station_service.dart` rewritten: connect sequence
  (115200, flush, HELLO, INFO, SUBS_READ, close-on-failure), op surface per D4,
  event decode plumbing, disconnected wiring.
- `lib/services/settings_service.dart`: v2 one-shot table load, batched
  SET upload for modified rows, 25 channel presets SF10/BW62.5, option maps.
- `lib/services/logging_service.dart`: ring buffer 2000, `~/.simpletracker/logs`
  (path_provider equivalent), levels, state transitions.
- Dart `FakeV2Device` harness (scripted byte-raw transport).
- Tests: session-vs-fake flows, settings load/upload arg-layout tests.
- **G2 exit:** critical agent verifies payload formats against spec §4/§5 and
  Java `GroundStationService`/`SettingsService`; harness reproduces Java
  scripted flows.

### Phase 3 — State cutover (gate G3)
- `lib/providers/tracker_provider.dart` rewritten event-driven on the Java
  `TrackerProvider` model: 2 s port scan + auto-connect single-device,
  state machine, connect sequence incl. caps-gated uid=0 subscribe,
  discovery window handling, selectRemoteUID (AUTO_PAIR) / unsubscribe(null),
  pair-status budget + first-telemetry confirm, voltage 30 s timer,
  reserved-channel bookkeeping, render rules (selected-uid only), offline.
- `lib/logic/telemetry_tracker.dart` aligned (10 s offline budget, vertical
  velocity, lone-local-fix surfacing); `geo_tools.dart` formula parity check
  vs Java `GeoUtils`.
- Delete: `serial_handler.dart`, `gps_parser.dart`, v1
  `ground_station_service.dart` remnants, `serial_command_queue.dart`,
  `serial_provider.dart` (empty), channel-scan provider logic (D1).
- Tests: provider flows vs scripted fake device (ported
  `TrackerProviderV2Test` scenarios incl. unselected-uid non-render).
- **G3 exit:** critical agent replays the Phase-6 gate checklist defect
  classes (N1–N12 pattern) against the Dart port; flutter test green.

### Phase 4 — UI cutover (gate G4)
- Tabs: Overview | Map | Settings | Serial Connection (channel scan removed).
- Overview: connection section (port combo + refresh + connect/disconnect),
  devices sidebar (Start/Stop Scan, progress, Clear, rows with PAIRED/NEW
  badge + CH/RSSI + Track button), 12-tile editable grid: drag move, resize
  grip, remove (× / Delete), columns spinner, reset, Add Tile menu, layout
  persisted (app-support dir — deliberately NOT Java's `~/.simpletracker/`
  path; parity scope is the format semantics: properties-style layout file,
  sanitize-on-load, malformed→default, empty layout honored).
- Settings tab enabled: channel preset combo, option combos/numeric fields,
  unsaved badges, upload runs asynchronously (never blocking the UI isolate),
  factory reset disabled with v2 message.
- Serial view: log ring display, raw input removed, Clear.
- Status bar: state dot + GS Port, GS UID, Remote, RSSI, Packet Age.
- Map: keep flutter_map + existing offline cache; add QR panel
  (open-in-browser), auto-center-once (prefer local), Remote/Local center
  buttons, distance/bearing/elevation + V/S/RSSI/Alt overlays (existing
  overlays verified against Java semantics).
- 1 Hz UI refresh tick.
- **G4 exit:** critical agent produces a feature-by-feature Java↔Flutter
  parity matrix from the inventories; every Java capability accounted for
  (implemented / consciously out of scope per D1–D4).

### Phase 5 — Hardware & docs (gate G5, final) — **BENCH PASSED 2026-12-15; FINAL GATE ACCEPTED 2026-12-16**
- Bench transcript (flutter test on the real desktop stack, units
  d0f85e68 = GS on hub port 1, ecceb7e8 = remote on port 2):
  - `connected: gsUid=d0f85e68 caps=0xb` (§5.4 sequence incl. uid=0
    LOCAL_FIX_STREAM subscribe)
  - `discovered: ecceb7e8 (rssi -25)` + DISCOVERY_DONE
  - `tracking: ecceb7e8` (SUBSCRIBE AUTO_PAIR → PAIR_STATUS ACKED)
  - EVT_TELEMETRY stream: 72 packets over the session at RSSI −24/−25
    (~2 s cadence); EVT_LOCAL_FIX: 75 renders (GAP L lone-local-fix
    surface proven; GPS fix content environmental)
  - `voltage: Battery ecceb7e8: 4105 mV (RSSI -24)` (first attempt)
  - `settings loaded: f=434000000 b=4 s=9` (§4.13 one-shot table)
  - 10 s soak: telemetry stream kept updating; `disconnected cleanly`
- **Bench-found defects, fixed on the spot** (all verified by the passing
  rerun):
  1. `getDeviceInfo` threw EINVAL reading USB descriptors of CDC-ACM
     ports under libserialport → device classification failed; fields now
     read independently with per-field fallback.
  2. `openPort` required the port to appear in the enumeration list, so
     `/dev/serial/by-id/...` selections could never open (Java resolves
     arbitrary paths) — membership check dropped.
  3. Provider 2 s port-scanner spuriously disconnected by-id sessions
     ("vanished" because libserialport lists /dev/ttyACM* only) — the
     existence check now also accepts an existing `/dev/` device file.
  4. The bench harness is now self-contained: it power-cycles both units
     (`SIMPLETRACKER_HUB=<uhubctl location>`) because a completed pair
     leaves the GS paired and the remote in tracker mode (volatile until
     power cycle) — a second run against stale state cannot discover or
     pair. Pair/voltage legs retry around the known immediate-reply
     lossiness; GPS-fix observation is recorded but not required (sky
     view), the protocol gates are the renders/streams.
- Android leg: **APK BUILT (2026-12-15)** — `flutter build apk --debug`
  ✓ (147 MB debug APK, applicationId com.blueskindesign.simpletracker,
  USB-host manifest + attach intent filter with the real tracker IDs
  VID 0xCafe/PID 0x4000). Setup on this machine: Android SDK at
  /opt/android-sdk (user-writable after `chown`; Gradle self-provisions
  components — installed via `utils/install-android-sdk.sh`: cmdline-tools
  latest, platform-tools, platforms android-36/35, build-tools 36.0.0 +
  36.1.0, NDK 28.2.13676358), system OpenJDK 21, `flutter config
  --android-sdk/--jdk-dir`. Platform modernization required for the
  current toolchain (Gradle 9.5 / AGP 9.3.1 / Kotlin 2.4.20, the
  flutter 3.50.3 template pins): `android/` regenerated from the current
  template with app bits re-applied (applicationId, USB manifest,
  device_filter); `usb_serial` bumped 0.5.2 → 0.6.0 (0.5.2's gradle script
  uses jcenter(), removed in Gradle 9; API surface verified unchanged);
  `flutter_libserialport` vendored to `third_party/` with its unused
  android platform dropped (same jcenter issue; desktop uses it, Android
  uses usb_serial). **ON-DEVICE (2026-12-15): INSTALLED + LAUNCHED
  VERIFIED** — `adb install` onto the attached Samsung SM-A346E (Galaxy
  A34), package com.blueskindesign.simpletracker v0.1.0 (minSdk 24,
  targetSdk 36); app launches, renders at the expected 1 Hz steady state,
  clean logcat (no flutter/usb_serial errors). Remaining: a live OTG
  session — tracker plugged into the phone — exercising the usb_serial
  transport, DTR/RTS assert and the USB_DEVICE_ATTACHED flow live.
  **ON-DEVICE RENDER FIXES (2026-12-15)**: two phone-width defects found
  via the on-device session (user symptom report + adb screencap pixel
  analysis: striped-overflow banner measured 776 px bottom-right, tile
  coverage 1.6%) and fixed + re-verified on the phone (grid coverage
  35.2%, zero banner pixels, clean logcat): (1) StatusBar Rows → Wrap
  (state/fields + indicators needed ~600dp on a ~400dp screen);
  (2) Overview narrow layout: the <900dp branch nested the Expanded
  grid section inside a SingleChildScrollView (unbounded-height flex
  error killed the whole center) — everything now lays out at natural
  height in one scroll view; desktop branch unchanged.
  **ANDROID UX PASS (2026-12-16, verified on-device)**: manual connection
  UI hidden on Android (provider auto-connects to the single attached
  tracker; desktop keeps Java-parity controls); tile values never
  overflow on ANY platform (single line that shrinks to fit via
  Expanded+FittedBox scaleDown — a wrapping 2-line value overflowed 1x1
  tiles, as the G4 review predicted); immersive sticky fullscreen.
  Pixel-verified portrait: tile grid renders, overflow-banner pixels
  zero on all four tabs, Map tab loads live OSM tiles.
- README v2 protocol section: done (features, protocol behaviour,
  threading model, test/bench commands) and refreshed after the tile/tab
  ergonomics rounds (commit 6be97fa).
- **FINAL GATE (2026-12-16): ACCEPT WITH NOTES** — independent critical
  review of the complete port: test suite re-run (65 passed + 1 skipped),
  analyzer verified, whole Dart v2/transport/service/provider/UI stack
  diff-read against the Java reference function-by-function. Protocol
  byte-for-byte identical (CRC, frame codec, session, events, GpsPacket,
  services); only intentional deviation: EVT_LORA_RX overrun drops the
  event instead of Java's zero-padding (correct + test-asserted). No
  blockers, no majors. Minors closed on the spot: DTR/RTS config failure
  now surfaces via the transport error channel (was silently swallowed),
  stale usb_serial 0.5.2 comment corrected to ^0.6.0, analyzer baseline
  reduced 19 → 16 (all `deprecated_member_use`). Backlogged from the
  review: desktop libserialport write() ignores partial-write counts
  (loop/sp_blocking_write under USB backpressure), pair watchdog, Android
  transport failure-mode tests.
- **G5 exit:** GO (final review) with the bench now executed and passing;
  reviewer notes folded in (map overlay wording, one-in-flight wording,
  runbook build prerequisite, D3 web wording).

## Backlog (out of scope for this port)
- Per-channel sweep scan (needs a v2 mechanism; D1).
- Settings persistence (device caps bit 2 = 0; SETTINGS_SAVE/RELOAD).
- DEBUG_MODE UI hook, SEND_AIR UI, radio config UI (Java parity: none).
- Web target.
- From the final-gate review (2026-12-16): desktop libserialport `write()`
  ignores the partial-write return count — drain the remainder or use a
  bounded blocking write so frames survive USB backpressure (Java's
  jSerialComm write is blocking). Pair watchdog (no local timeout if
  firmware never emits PAIR_STATUS and telemetry never flows). Android
  usb_serial failure-mode test matrix (unplug mid-op, permission revoke).
