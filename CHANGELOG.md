# Changelog

All notable changes to Pluck are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Collapsible sidebar** with a title-bar toggle and **View → Hide/Show Sidebar** (`Cmd+B`), remembered across launches.
- **Title-bar engine button** and an **Engine** menu, so `Ctrl+Space` and `Cmd+.` work while the sidebar is hidden.
- **Per-plugin minimum editor sizes** (Helix Native 954×425, Helix Stadium Native 853×600); the window's minimum adds the sidebar's width while it is shown. See `docs/plugin-editor-sizing.md`.

### Changed
- **Plugin switcher** buttons use the same flat style as the title-bar sidebar and engine buttons, with quick tooltips showing `Cmd+1` and `Cmd+2`.
- **In-process AU hosting, one plugin per launch:** the editor now resizes in step with the sidebar slide. Switching to the other plugin restarts Pluck (about 2 s) so the two plugins never share a process. See `docs/plugin-loading.md`.
- **No plugin crash isolation:** plugins run inside Pluck's own process again, so a plugin crash also quits Pluck, as it did before 1.1.
- **Title bar:** the window title is no longer shown, including the active plugin's name that 1.1 showed there when only one plugin is installed.
- **Building from source** now needs Xcode 26 or later (macOS 26 SDK).
- **Editor sizing:** the editor fills the window down to the plugin's minimum, instead of keeping its default size and being clipped in smaller windows.
- **Auto-fit:** the window is fitted to the plugin's default editor size on a first launch only. A restored window, including after a plugin switch, keeps the size it was left at.

### Fixed
- The title-bar part of the sidebar and divider no longer freezes during the sidebar slide.
- **Plugin isolation:** a failed plugin load, a restart that could not be scheduled, or a rescan after an uninstall can no longer load both Line 6 plugins into one process. A failed restart restores the previous plugin selection.
- **Relaunch helper:** gives up after 15 s if Pluck has not quit, so quitting later no longer reopens the app, and logs when the app can't be reopened.
- **Resume prompt:** switching plugins while the engine is running prompts `Ctrl+Space` to resume again after the restart, also above the editor while the sidebar is hidden. Audio never restarts by itself.
- **Engine errors with the sidebar hidden:** a failed start, a denied microphone permission, or a disconnected device now shows above the plugin editor, with buttons to show the sidebar or open Privacy Settings. Before, the error was only visible in the sidebar.
- **Window growth:** a window too small for the editor's minimum grows once per geometry instead of retrying every 0.3 s when the screen has no room, is left alone in full screen, and is no longer shrunk or moved when it cannot grow.
- **Failed start:** after a start that fails, changing a device, channel or buffer size no longer starts live audio or changes hardware buffer sizes. Only Start does.
- **Audio configuration change:** when the output engine stops itself after a hardware configuration change (a new sample rate, for example), Pluck stops and says so instead of still showing "Engine active."
- **Latency readout:** the estimated round-trip latency now updates when the buffer size changes while the engine is running, from the size the hardware accepted.
- **Clamped buffer sizes:** when the hardware accepts a different buffer size than requested, the ring buffer's target and latency cushion now use the accepted size at start, matching the size shown.

## [1.1] - 2026-12-21

### Added
- **Line 6 Helix Stadium Native support** (`aumf/6C63/LSIX`) alongside **Line 6 Helix Native** (`aumf/6HPA/LSIX`).
- **Unified toolbar plugin switcher** (`Helix Native` | `Helix Stadium`) shown automatically when both plugins are installed, hidden when only one is present (with the active plugin shown in the window title).
- **Plugin menu & shortcuts**: `Cmd+1` (Helix Native), `Cmd+2` (Helix Stadium Native), and `Rescan Plugins` in the macOS menu bar.
- **Per-plugin tone persistence**: Independent state files (`preset-helix-native.plist` and `preset-helix-stadium.plist`) with automatic migration of legacy `preset.plist` for Helix Native.
- **AU plugin latency reporting**: Includes reported Audio Unit DSP latency in the estimated round-trip latency readout and Audio Diagnostics report.
- **Recovery controls**: Added `Rescan Plugins` on the missing-plugin screen and `Retry` on plugin load errors.

### Changed
- **Out-of-process AU hosting** (`.loadOutOfProcess`): Isolates Line 6 Audio Units in Apple's `AUHostingService` to prevent Objective-C class collisions between Helix Native and Helix Stadium Native and keep Pluck resilient to plugin crashes.
- **Window & editor layout**: Auto-fits window dimensions to the active plugin's native editor size (`1034×656` for Helix Native, `1280×720` for Helix Stadium Native) clamped to the screen's visible frame, with an auto-hiding scroll container so the left sidebar is never clipped.
- **Safe live plugin switching**: Switching plugins stops an active audio engine first and prompts `Ctrl+Space` to resume, avoiding sudden volume jumps between presets.
- **Explicit Bus 0 routing**: Connects mono input to Bus 0 explicitly to support Helix Stadium Native's additional SideChain input bus.

## [1.0] - 2026-12-19

### Added
- Initial open-source release of Pluck for macOS 12.0+ (Apple Silicon & Intel Universal binary, Developer ID signed & notarized).
- Dedicated CoreAudio AUHAL input capture with lock-free atomic SPSC ring buffer and adaptive clock drift protection.
- Independent input/output device and channel routing, Multi-Output aggregate support, hardware-clamped buffer sizes, 30 Hz VU meters, and instant Panic Mute (`Cmd+.`).
- Line 6 Helix Native (`aumf/6HPA/LSIX`) Audio Unit hosting and automatic preset persistence.
