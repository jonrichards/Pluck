# MIDI support

**Status:** Approved design, ready for implementation.

## Context

Line 6 Helix Native (`aumf/6HPA/LSIX`) and Helix Stadium Native (`aumf/6C63/LSIX`) are both Audio Unit Music Effect (`aumf`) plugins. Verified against the installed plugins (Helix Native 3.82 and Helix Stadium Native 1.5.0), both expose `AUAudioUnit.scheduleMIDIEventBlock` and accept standard MIDI 1.0 messages directly for preset switching (Program Change, with `CC 32` Bank/Setlist Select LSB before `PC`), snapshots (`CC 69`), stomp toggles, and wah/volume expression pedals (via MIDI Learn). Helix *hardware* default CCs (tuner `CC 68`, tap tempo `CC 64`, footswitches `CC 49–58`, EXP `CC 1–3`) are not acted on by Native unless mapped with MIDI Learn.

Pluck currently hosts the audio path only and does not open CoreMIDI. Adding a lightweight MIDI pass-through layer lets guitarists control Helix hands-free with USB, 5-pin, or Bluetooth LE foot controllers (e.g., M-VAVE Chocolate, XSONIC Airstep, Hotone Ampero Control, Morningstar) or from other macOS apps (DAWs, backing-track players, Stream Deck) without leaving Pluck's low-latency standalone workflow.

## Goals and non-goals (v1)

### Goals
- Forward incoming MIDI 1.0 Channel Voice messages directly to the active Line 6 Audio Unit with sub-millisecond, real-time delivery.
- Zero-config default: plug in or connect a foot controller and it works immediately (`All Devices`, all 16 MIDI channels forwarded untouched).
- Built-in **Bluetooth MIDI…** pairing window (`CoreAudioKit.CABTLEMIDIWindowController`) so daily wireless pedal users can connect/reconnect directly inside Pluck without hunting for macOS Audio MIDI Setup.
- Expose a virtual MIDI destination named **`Pluck`** so other macOS apps can send MIDI straight into Pluck without configuring the macOS IAC Driver.
- Make MIDI easy to understand and debug for users who are new to MIDI (state-aware activity LED, human-readable last-message readout with Helix tooltips, click-to-open MIDI Monitor with a test sender, and diagnostics output).
- Stay strictly compliant with Pluck's engineering bar: macOS 12.0 deployment target, `SWIFT_STRICT_CONCURRENCY = complete`, ThreadSanitizer-clean, 0 Hz idle CPU overhead, and hermetic unit tests.

### Non-goals (deferred past v1)
- **Controlling Pluck itself via MIDI** (e.g., mapping a footswitch to Bypass, Panic, or Start/Stop Engine).
- **MIDI Clock / host tempo sync** (`0xF8` clock forwarding or `musicalContextBlock` tempo generation).
- **MIDI Output / controller feedback** (sending LED states or preset names back to pedals via `MIDIOutputEventBlock`).
- **MIDI channel filtering/remapping in Pluck.** Helix already provides global and per-preset MIDI channel configuration and MIDI Learn; keeping Pluck Omni avoids a second place where channel mismatches hide.

---

## User experience

### 1. Compact 2-row `MIDI` section in the sidebar

Pluck's current sidebar is ~695 pt tall, fitting inside the default `760 pt` window without scrolling. To preserve that zero-scroll default (while Helix Native's 425 pt minimum still scrolls cleanly), the `MIDI` section uses a tight **2-row (~48 pt)** layout between `AUDIO ROUTING` and `PERFORMANCE`:

```
MIDI              ●  Ch 1 · CC 69 = 2  ↗   ← row 1: header + state LED + clickable Monitor pill
[ All Devices                        ▾ ]   ← row 2: source picker
```

**Source picker options:**
1. **All Devices** *(default)* — listens to every connected hardware/Bluetooth CoreMIDI source **plus** the `Pluck (Virtual)` destination.
2. **Pluck (Virtual)** — listens only to other macOS apps sending to the `Pluck` virtual port (ignores physical gear).
3. **\<Device Display Name\>** — listens only to that specific CoreMIDI source (using `kMIDIPropertyDisplayName`, e.g., `Scarlett 4i4 USB Port 1`, so multi-port interfaces aren't all named `Port 1`).
4. **\<Saved Device\> (Disconnected)** — shown only if the user previously selected a specific device that is currently unplugged/offline; preserves the preference and auto-reconnects when plugged back in.
5. **Off** — ignores all hardware and virtual MIDI inputs.

**State-aware activity dot & readout pill (prevents beginner confusion):**
- **Green blink (~150 ms)** when a message arrives and is **forwarded** to the running plugin.
- **Amber blink (~150 ms)** + tooltip/Monitor notice `"Monitoring — start engine to send to Helix"` when a message arrives while the audio engine is **stopped**.
  - *Why:* Verified empirically that Helix's AU returns `kAudioUnitErr_Uninitialized` (`-10867`) until the engine is running, and `scheduleMIDIEventBlock` only delivers during audio render. Monitoring while stopped lets a guitarist verify their pedal cable/channel before unmuting audio, while the amber state makes it obvious why Helix isn't reacting yet.
- **Dim grey dot** when idle; muted styling when picker is `Off`.
- **No-device calm state:** When no hardware MIDI devices are connected and picker is `All Devices`, the pill reads `"Monitor ↗"` (tooltip: `"Listening for MIDI (Virtual 'Pluck' ready)"`) — never an error.

**Plain-English message formatting & Helix tooltips:**
- Format channel as **1–16** (human convention, not 0–15).
- Compact pill examples:
  - `Ch 1 · CC 69 = 2` (tooltip: *Control Change #69, value 2 — Helix Snapshot 3*)
  - `Ch 1 · PC 4` (tooltip: *Program Change #4 — switches Helix preset*)
  - `Ch 1 · Note C3 (60)` (tooltip: *Note On C3 (60), velocity 100*)
  - `Ch 1 · Bend 8192`
- Hover tooltips and MIDI Monitor detail translate Helix messages Native acts on directly (`PC` presets, `CC 32` Setlist paired with `PC`, `CC 69` Snapshots 1–8 / Next / Prev). Helix hardware defaults (`CC 1–3` EXP, `CC 49–58` Footswitches, `CC 64` Tap Tempo, `CC 68` Tuner) are labelled *"(hardware only — use Learn)"* so a green `Forwarded` badge never implies Native will react.

### 2. Click-to-open MIDI Monitor popover (easy setup & debugging)

A single-line readout misses rapid bursts (e.g., Bank Select `CC 32` + Program Change `PC 4`, or expression pedal sweeps). Clicking the readout pill (or **Engine → MIDI Monitor…**) opens a lightweight popover containing:
- **Rolling log (last 50 messages):** timestamp, source name, channel, decoded message (+ Helix hint where applicable), and delivery badge (`Forwarded`, `Engine stopped`, or `Muted`).
- **Clear** and **Copy Log** buttons (ready to paste into a bug report or forum post).
- **Test MIDI bar** (injects messages straight into the active AU so anyone can bisect *pedal/Mac vs. Helix* or trigger Helix MIDI Learn without owning a pedal):
  - **Prev Snapshot** (`CC 69 = 9`) and **Next Snapshot** (`CC 69 = 8`) buttons — verified directly against Helix Native 3.82 (note: Helix Native ignores `CC 68` hardware Tuner).
  - **Custom send row**: Channel (`1–16`), Type (`CC` / `PC`), Number (`0–127`), Value (`0–127`, for CC) + **Send** (disabled until both fields hold whole numbers 0–127).
  - Disabled when stopped, with an inline **Start Engine** button so users never have to leave the popover.
- **Status badge** reflects the real forwarding state: `Forwarding · <input>`, `Engine Stopped`, `Plugin Not Accepting MIDI`, `<Device> Disconnected`, or `Muted`.
- **Beginner MIDI Learn hint** (1 line): *"In Helix: right-click a block or knob → Bypass/Controller Assign → Learn, then press your pedal."*
- **Bluetooth MIDI…** button (opens Apple's native `CABTLEMIDIWindowController` pairing window) and an **Audio MIDI Setup…** fallback link.

### 3. Built-in Bluetooth MIDI pairing (`CABTLEMIDIWindowController`)

Wireless BLE MIDI pedals (M-VAVE Chocolate, XSONIC Airstep, Hotone Ampero Control, Boss EV-1-WL) do not pair through macOS System Settings → Bluetooth and often require reconnecting after Mac sleep.
- Pluck embeds Apple's native `CoreAudioKit.CABTLEMIDIWindowController` (available since macOS 10.11; `CABTMIDICentralViewController` is iOS-only).
- Accessible from both the **MIDI Monitor popover** (`Bluetooth MIDI…`) and the **Engine** menu (**Engine → Bluetooth MIDI…**), so it works even with the sidebar collapsed.
- Retains a single lazy `CABTLEMIDIWindowController` instance on `@MainActor` so re-clicking focuses the existing window instead of spawning duplicates.
- **Permissions & Hardened Runtime:**
  - Add `NSBluetoothAlwaysUsageDescription` to [Info.plist](file:///Users/filiptepper/Code/Pluck/Pluck/Info.plist): *"Pluck uses Bluetooth to discover and connect to wireless MIDI foot controllers and pedals."*
  - macOS only prompts for Bluetooth permission the **first time the user opens Bluetooth MIDI…** — USB/5-pin-only users never see a Bluetooth prompt.
  - No new entitlement is required in [Pluck.entitlements](file:///Users/filiptepper/Code/Pluck/Pluck/Pluck.entitlements) (Pluck uses Hardened Runtime without App Sandbox).

### 4. Bypass, hot-plugging, and plugin switching

- **Bypass Plugin checked:** Pluck **continues forwarding MIDI** to Helix. `shouldBypassEffect` only bypasses audio DSP; switching presets or snapshots silently while bypassed is standard live workflow.
- **Unplugging a MIDI pedal:** Unlike an audio interface disconnect (which stops the engine for acoustic safety), a MIDI disconnect **never stops audio**. If a specific device was selected, it displays `(Disconnected)` and silently reconnects when replugged.
- **Switching plugins (Helix Native ↔ Helix Stadium Native):** Pluck relaunches cleanly (see [Plugin loading](plugin-loading.md)). The selected MIDI mode/device is persisted in `UserDefaults`, and the `Pluck` virtual MIDI destination is disposed on termination and recreated on launch.

---

## Architecture & threading

### Signal & data flow

```
[ Hardware / BLE MIDI Sources ]      [ Other Apps → Virtual "Pluck" ]
               │                                     │
               └──────────────┬──────────────────────┘
                              ▼
             [ CoreMIDI Receive Callbacks (RT Threads) ]
                              │
               (UMP ._1_0 → 2- or 3-byte MIDI 1.0)
               (Drop Clock 0xF8, Active Sensing 0xFE, SysEx)
                              │
              ┌───────────────┴───────────────────────────────┐
              ▼                                               ▼
   [ MIDISink (os_unfair_lock) ]            [ 64-Slot MPSC Ring (os_unfair_lock) ]
              │                               (pre-allocated value structs, 0 allocs)
              ▼                                               │
   [ AUScheduleMIDIEventBlock ]             [ DispatchSourceUserDataOr.or(data: 1) ]
   (AUEventSampleTimeImmediate)               (lock-free wakeup; 0 Hz when idle,
              │                                coalesced ≤ 20 Hz during bursts)
              ▼                                               ▼
   [ Helix Native / Stadium AU ]            [ MIDIActivityModel (@MainActor) ]
                                                              │
                                                              ▼
                                            [ Sidebar LED + MIDI Monitor Popover ]
```

### Real-time safety & concurrency invariants

1. **MPSC-safe, zero-allocation event buffer + 0 Hz idle CPU.**
   - CoreMIDI can invoke the hardware `MIDIInputPort` callback and the virtual `MIDIDestination` callback concurrently (multi-producer). An SPSC ring buffer would race under ThreadSanitizer.
   - Instead, incoming events append to a pre-allocated 64-slot fixed array (`MIDIRawEvent`: timestamp, source tag, status, data1, data2, length, delivery status — pure value type, zero heap allocation) guarded by its own dedicated `os_unfair_lock` (~20 ns per write, separate from the AU sink lock).
   - After writing, the CoreMIDI callback calls `uiWakeSource.or(data: 1)` (`DispatchSourceUserDataOr`, lock-free atomic OR in libdispatch).
   - On the main queue, the source handler drains pending events into `MIDIActivityModel` (isolated `@MainActor ObservableObject`, matching [AudioMeterModel](file:///Users/filiptepper/Code/Pluck/Pluck/LevelMeterView.swift)), throttled to at most once every 50 ms (≤ 20 Hz) during continuous expression-pedal sweeps, and schedules a one-shot 150 ms LED fade-out work item. **When no MIDI arrives, CPU wakeups are 0.0 Hz.**
   - No custom bit-packing changes are needed in [PluckAtomics.h](file:///Users/filiptepper/Code/Pluck/Pluck/PluckAtomics.h).
2. **ThreadSanitizer-safe AU sink handoff.**
   - `MIDISink` guards `AUScheduleMIDIEventBlock?` with a macOS 12-compatible `os_unfair_lock` wrapper (`UnfairLock`, since `OSAllocatedUnfairLock` requires macOS 13+).
   - `AudioQueueWorker` installs the block right **after** `backend.configureAndStart` succeeds and clears it to `nil` right **before** `backend.stopAll()` tears down the engine.
   - Holding the uncontended `os_unfair_lock` across the `<1 µs` lock-free `scheduleMIDIEventBlock` call guarantees zero use-after-free and zero TSan data races during engine stop/reconfigure.
3. **Correct MIDI 1.0 UMP decoding (macOS 12.0 safe).**
   - Use `MIDIInputPortCreateWithProtocol(..., ._1_0, ...)` and `MIDIDestinationCreateWithProtocol(..., ._1_0, ...)` (macOS 11.0+). CoreMIDI expands legacy running status automatically into 32-bit UMP words.
   - Iterate `MIDIEventList` manually with `MIDIEventPacketNext` (macOS 11.0+) — **do not** use `MIDIEventListForEachEvent` (macOS 13.0+).
   - Only forward UMP Message Type `0x2` (MIDI 1.0 Channel Voice). Compute exact byte length from status high nibble:
     - **2 bytes:** Program Change (`0xC0`), Channel Pressure (`0xD0`).
     - **3 bytes:** Note Off (`0x80`), Note On (`0x90`), Poly Pressure (`0xA0`), Control Change (`0xB0`), Pitch Bend (`0xE0`).
   - Always pass `AUEventSampleTimeImmediate` (never a raw CoreMIDI Mach timestamp, which is in host ticks, not audio sample time) and `cable: 0`.
   - Ignore System Real-Time (`0xF8` Clock, `0xFE` Active Sensing) and SysEx (`0xF0`) so background keep-alive pings never spam the activity LED or Monitor log.

### CoreMIDI discovery, reconnect & persistence details

- **Device identity & resilient reconnect:** Read `kMIDIPropertyUniqueID` (`MIDIUniqueID` / `Int32`) and `kMIDIPropertyDisplayName` (fallback `kMIDIPropertyName`). Because some inexpensive class-compliant USB-MIDI cables report `uniqueID == 0` or change IDs across USB ports, saved specific-device matching resolves in order:
  1. Match by `uniqueID` when `savedUniqueID != 0`.
  2. Fallback match by exact `displayName`.
- **Offline filtering:** Skip sources where `kMIDIPropertyOffline == 1` so unplugged ghost devices from Audio MIDI Setup never clutter the picker.
- **Topology notifications:** Handle `kMIDIMsgSetupChanged`, `kMIDIMsgObjectAdded`, `kMIDIMsgObjectRemoved`, and `kMIDIMsgPropertyChanged` via `MIDIClientCreateWithBlock`, debounced (~50 ms) before refreshing connections and publishing the updated device list to `@MainActor`.
- **Persistence (`UserDefaults`):**
  - `pluck.midiSelectionMode`: `"all"` (default), `"virtual"`, `"device"`, or `"off"`.
  - `pluck.midiSelectedSourceUniqueID`: `Int32` (when mode is `"device"`).
  - `pluck.midiSelectedSourceName`: `String` (fallback match + label for `"(Disconnected)"`).
- **Diagnostics (`Help → Copy Audio Diagnostics`):** Append a `MIDI` block reporting selection mode, connected sources (name + unique ID), virtual port status, forwarding status (`Active` / `Paused (Engine Stopped)` / `Off`), and received/forwarded counts.

### Planned file layout

1. `Pluck/MIDIHelper.swift` — `MIDISource`, `MIDIMessage` (UMP parser, 2/3-byte encoding, formatter + Helix CC hints), `UnfairLock`, `MIDIRingBuffer` (64-slot MPSC), `MIDIHardwareProviding` protocol, and `SystemMIDIHardware` CoreMIDI implementation.
2. `Pluck/MIDIManager.swift` — `@MainActor` manager owning selection persistence, resilient hot-plug reconnect, `MIDISink` bridge, `DispatchSourceUserDataOr` coalescing, `MIDIActivityModel`, `sendTestMessage()`, and `showBluetoothMIDIWindow()`.
3. `Pluck/MIDIControlView.swift` — Compact 2-row sidebar `MIDI` section + click-to-open `MIDIMonitorPopover`.
4. Integration edits in [AudioEngineManager.swift](file:///Users/filiptepper/Code/Pluck/Pluck/AudioEngineManager.swift), [ContentView.swift](file:///Users/filiptepper/Code/Pluck/Pluck/ContentView.swift), [PluckApp.swift](file:///Users/filiptepper/Code/Pluck/Pluck/PluckApp.swift), [Info.plist](file:///Users/filiptepper/Code/Pluck/Pluck/Info.plist), and [generate_xcodeproj.py](file:///Users/filiptepper/Code/Pluck/generate_xcodeproj.py).
5. Hermetic tests in [PluckTests.swift](file:///Users/filiptepper/Code/Pluck/PluckTests/PluckTests.swift).

---

## Testing & verification strategy

### Automated unit tests (`make test`, hermetic + TSan)
`AppDelegate.isTesting` already avoids touching real hardware. `MIDIManager` takes an injected `MIDIHardwareProviding` mock so tests never contact `MIDIServer`, create a real virtual port, or open CoreBluetooth:
1. **UMP parsing & byte-length tests:** verify 2-byte (`PC`, `Channel Pressure`) vs 3-byte (`CC`, `Note On/Off`, `Pitch Bend`), channel extraction (1–16), Note On vel 0 formatting, Helix CC tooltips, and filtering of Clock (`0xF8`), Active Sensing (`0xFE`), and SysEx.
2. **Selection & persistence tests:** `All Devices`, `Pluck (Virtual)`, specific device, `Off` (verifying `Off` blocks the virtual port too), and round-trip `UserDefaults` restore.
3. **Resilient hot-plug & offline tests:** unplugging a selected device preserves selection as `(Disconnected)` without stopping audio; replugging reconnects by `uniqueID` or falls back to `displayName` when `uniqueID == 0`; offline endpoints are excluded from the live picker.
4. **Engine lifecycle, Test MIDI & TSan concurrency tests:** messages while stopped update `MIDIActivityModel` with `engineStopped` status and do not invoke the AU sink; messages while running invoke the sink with `AUEventSampleTimeImmediate`; `sendTestMessage` forwards when running and no-ops safely when stopped; concurrent hardware + virtual bursts alongside start/stop pass ThreadSanitizer cleanly.

### Manual end-to-end verification (no pedal required)
1. Launch Pluck (`make run`), load Helix Native or Helix Stadium Native, start the engine.
2. Click the MIDI pill → **Prev Snapshot** and **Next Snapshot** → confirm Helix visibly reacts in both plugins.
3. Send MIDI from a second process to the `"Pluck"` virtual destination via a small `swift` test script sending `CC 69 = 0..3` and `PC 0..3`, confirming both the MIDI Monitor log and live Helix switching.
4. Click **Bluetooth MIDI…** → verify the native macOS Bluetooth MIDI pairing window opens cleanly and prompts once for Bluetooth permission.
5. Stop the engine, send another message, verify the amber stopped indicator and `"Engine stopped"` status in the Monitor log.

---

## Design review changelog (v1 draft → approved)

| Area | Earlier draft | Approved design |
| --- | --- | --- |
| Monitor ring buffer | SPSC ring buffer (races with 2 CoreMIDI callbacks). | Pre-allocated 64-slot MPSC ring behind its own `os_unfair_lock` (~20 ns, 0 allocs, TSan-safe). |
| UI updates | Always-on 20 Hz polling timer whenever MIDI ≠ `Off`. | Lock-free `DispatchSourceUserDataOr` wakeup: 0 Hz when idle, throttled ≤ 20 Hz under load. |
| Saved device reconnect | Matched strictly by `kMIDIPropertyUniqueID`. | Match non-zero `uniqueID`, fallback to exact `displayName` for cheap `uniqueID == 0` cables. |
| Test MIDI sender | Single fixed `CC 69 = 0` button (no-op on Snapshot 1). | **Prev Snapshot (`CC 69 = 9`)**, **Next Snapshot (`CC 69 = 8`)**, and custom **Ch / CC / PC** fields. |
| Sidebar height | 3-row (~75 pt) section causing scroll at 760 pt. | Tight 2-row (~48 pt) section keeping the default 760 pt sidebar scroll-free. |
| Bluetooth MIDI | Deferred to external Audio MIDI Setup app. | Built-in `CoreAudioKit.CABTLEMIDIWindowController` (`Bluetooth MIDI…` in Monitor + Engine menu + `NSBluetoothAlwaysUsageDescription` in `Info.plist`). |
