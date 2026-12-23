# Pluck

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Pluck is a lightweight, dedicated macOS host application built for running **Line 6 Helix Native** and **Helix Stadium Native** Audio Unit (AU) plugins for ultra-low-latency live guitar playing.

It decouples input and output routing, letting you plug your guitar into any physical audio interface (e.g. Focusrite Scarlett, iRig, MOTU) and route processed output directly to any output device (headphones, studio monitors, or Multi-Output configurations) without requiring manual aggregate device setup in Audio MIDI Setup.

---

## Key Features

- **Dedicated CoreAudio HAL Input Capturer**: Direct, low-overhead hardware capture via AUHAL with exact channel mapping.
- **Lock-Free Atomic SPSC Ring Buffer**: Power-of-two, memory-barrier synchronized lock-free ring buffer bridging the real-time IO render thread to `AVAudioSourceNode` without lock contention or memory allocation.
- **Adaptive Clock Drift Protection**: Monitors fill levels between independent input and output hardware clocks, preventing buffer underruns while maintaining minimal latency.
- **Flexible Channel Routing**: Select any physical input channel (e.g. Input 1 or Input 2) and route to stereo or multi-channel outputs with automatic channel mirroring.
- **Hardware-Clamped Buffer Sizes**: Select buffer frame sizes (32, 64, 128, 256, 512 samples) automatically validated and clamped to your output device's supported hardware range, with live round-trip latency display.
- **State & Tone Persistence**: Automatically saves and restores your selected input/output devices, input channel, buffer size, active plugin, and independent tone presets for Helix Native and Helix Stadium Native.
- **Real-Time VU Meters**: Thread-safe atomic level meters with dBFS readout and peak monitoring.
- **Native Plugin GUI & Toolbar Switcher**: Dynamically locates and embeds **Line 6 Helix Native** (`aumf/6HPA/LSIX`) and **Line 6 Helix Stadium Native** (`aumf/6C63/LSIX`) with first-launch auto-fit window sizing and a unified toolbar switcher when both are installed. The two plugins share Objective-C class names, so Pluck loads only one per launch: switching plugins quickly restarts Pluck with the other one.
- **Instant Panic Mute**: One-click and keyboard shortcut (`Cmd+.`) panic button to mute all audio and stop the engine immediately.
- **Collapsible Sidebar**: Hide the controls sidebar with the title-bar sidebar button or **View → Hide Sidebar** (`Cmd+B`) to give the plugin editor the full window width. Pluck remembers whether it was hidden.
- **Title-Bar Engine Button**: Start and stop the audio engine from the title bar, even while the sidebar is hidden. Engine errors then show in a bar above the plugin editor.
- **MIDI & Bluetooth MIDI Support**: Plug-and-play MIDI 1.0 forwarding to Helix Native and Helix Stadium Native from USB, 5-pin, Bluetooth LE pedals (built-in **Bluetooth MIDI…** pairing), and a virtual **`Pluck`** MIDI port for DAWs/backing-track apps — complete with a live **MIDI Monitor** and **Test MIDI** sender.

---

## Prerequisites

- **macOS**: 12.0 (Monterey) or later
- **Audio Plugin**: Line 6 Helix Native and/or Line 6 Helix Stadium Native Audio Unit (`.component`) installed on your system.
- **Xcode**: Xcode 26 or later if building from source, because the sources use macOS 26 SDK APIs (the Command Line Tools alone are not enough). The built app still runs on macOS 12.0 or later.

---

## Installation (Pre-built Release)

Official releases are **Developer ID signed, notarized, Universal binaries** (Apple Silicon & Intel):

1. Download the latest `Pluck-<version>.dmg` from the [Releases](https://github.com/filiptepper/Pluck/releases) page.
2. Open the `.dmg` and drag `Pluck.app` into `/Applications`.
3. Launch **Pluck** and grant Microphone access when prompted (required by macOS to read your guitar audio interface).

### Troubleshooting: Silent Input After Updating
If you get no input signal after replacing `Pluck.app` (especially with locally built / unsigned builds), toggle **System Settings -> Privacy & Security -> Microphone -> Pluck** off and back on, or run:
```bash
tccutil reset Microphone pl.tepper.Pluck
```

---

## Quick Start (Build & Run from Source)

Pluck does not track bulky `.xcodeproj` bundles in Git. Instead, it generates a clean project on build.

1. **Clone the repository**:
   ```bash
   git clone https://github.com/filiptepper/Pluck.git
   cd Pluck
   ```

2. **Generate the Xcode project**:
   ```bash
   make generate
   ```

3. **Build the application**:
   ```bash
   make build
   ```

4. **Run the test suite**:
   ```bash
   make test
   ```

5. **Run the application**:
   ```bash
   make run
   ```

---

## Architecture

`AVAudioEngine` attaches directly to a single hardware output device. To capture from a separate physical guitar interface without creating system-wide aggregate devices:

```
[ Guitar Audio Interface ]
           │
           ▼
[ CoreAudio AUHAL Input Capturer ] (Element 1, Output Scope)
           │
           ▼
[ Lock-Free Atomic SPSC Ring Buffer ] (Power-of-2, Memory Barriers)
           │
           ▼
[ AVAudioSourceNode ]
           │
           ▼
[ Line 6 Helix Native / Helix Stadium Native AU ] (Stereo Processing)
           │
           ▼
[ AVAudioEngine OutputNode ] (Multi-Channel Mirroring)
           │
           ▼
[ Headphones / Monitors ]
```

1. **Input Stage:** An `AUHAL` audio unit attaches directly to the selected hardware input device on Element 1. It extracts the chosen mono input channel and writes incoming samples into a lock-free single-producer single-consumer ring buffer.
2. **Buffering & Drift:** The ring buffer uses monotonic atomic counters (C11 `stdatomic` with acquire/release ordering) with wrap-around masking. When independent hardware clocks drift, an adaptive latency window adjusts read pointers without stalling audio.
3. **Processing & Output:** `AVAudioSourceNode` pulls samples from the ring buffer, feeding them into `AVAudioEngine`. Audio passes through the active Line 6 Audio Unit (Helix Native or Helix Stadium Native), through volume/metering taps, and into the hardware output device.

The Audio Unit is loaded into Pluck's own process, so a plugin crash also quits Pluck. See [Plugin loading](docs/plugin-loading.md).

---

## Keyboard Shortcuts

- **Ctrl + Space**: Toggle Audio Engine (Start / Stop).
- **Cmd + .**: Panic (Stop engine and mute all audio immediately).
- **Cmd + 1**: Switch to Helix Native (when installed).
- **Cmd + 2**: Switch to Helix Stadium Native (when installed).
- **Cmd + B**: Show / Hide Sidebar.

Start/Stop and Panic are also in the **Engine** menu, so their shortcuts work while the sidebar is hidden.

---

## Feedback & Contributing

Found a bug, hit a weird audio interface quirk, or have an idea? Please open an issue on [GitHub Issues](https://github.com/filiptepper/Pluck/issues) — every report helps!

Pull requests are very welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on code style, concurrency rules, and PR workflow.

---

## Trademark Disclaimer

Line 6 and Helix are registered trademarks of Yamaha Guitar Group, Inc. Pluck is an independent open-source project and is not affiliated with, endorsed by, or sponsored by Yamaha Guitar Group, Inc. or Line 6.

---

## License

This project is licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
