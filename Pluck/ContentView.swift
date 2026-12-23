import SwiftUI
import AppKit

/// Pluck's main window: a collapsible sidebar of engine, routing and performance controls
/// next to the hosted plugin's editor.
struct ContentView: View {
    /// `UserDefaults` key for whether the sidebar is collapsed; shared with the View menu command.
    static let sidebarCollapsedKey = "pluck.isSidebarCollapsed"

    /// Width of the sidebar, including its padding.
    private static let sidebarWidth: CGFloat = 290

    @ObservedObject var manager: AudioEngineManager

    /// Whether the sidebar is hidden, giving the plugin editor the window's full width.
    /// Persisted so it survives relaunch.
    @AppStorage(ContentView.sidebarCollapsedKey) private var isSidebarCollapsed = false
    @State private var isMIDIMonitorPresented = false

    private var bufferSizeOptions: [UInt32] {
        var sizes = Set(AudioEngineManager.availableBufferSizes)
        sizes.insert(manager.selectedBufferSize)
        return sizes.sorted()
    }

    var body: some View {
        HStack(spacing: 0) {
            if !isSidebarCollapsed {
                sidebar
                    .transition(.move(edge: .leading))

                Rectangle()
                    .fill(Color(NSColor.separatorColor))
                    .frame(width: 1)
                    .edgesIgnoringSafeArea(.all)
                    .transition(.move(edge: .leading))
            }

            editor
        }
        .frame(minWidth: minWindowWidth, idealWidth: 1580, maxWidth: .infinity, minHeight: editorMinSize.height, idealHeight: 760, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: isSidebarCollapsed)
        .navigationTitle(manager.windowTitle)
        .modifier(TitleBarToolbar(isSidebarCollapsed: $isSidebarCollapsed, manager: manager))
        .onAppear {
            manager.activate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pluckOpenMIDIMonitor)) { _ in
            guard isSidebarCollapsed else {
                isMIDIMonitorPresented = true
                return
            }
            // Show the sidebar without the slide animation so the popover anchors to its
            // final position, then present on the next run-loop pass after layout.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isSidebarCollapsed = false
            }
            DispatchQueue.main.async {
                isMIDIMonitorPresented = true
            }
        }
    }

    /// Smallest size of the plugin editor area for the current plugin. The window's minimum
    /// height is this height; the sidebar scrolls when it doesn't fit.
    private var editorMinSize: CGSize {
        manager.hasAnySupportedPlugin ? manager.selectedPlugin.minimumEditorSize : SupportedPlugin.fallbackMinimumEditorSize
    }

    /// The window's minimum width: room for the plugin editor, plus the sidebar when it is shown.
    private var minWindowWidth: CGFloat {
        isSidebarCollapsed ? editorMinSize.width : editorMinSize.width + Self.sidebarWidth + 1
    }

    /// Left-hand controls: scrolls when it doesn't fit; PANIC stays pinned below it.
    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    // Mic Permission Warning
                    if manager.micPermissionDenied {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Microphone Access Required", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.orange)
                            Button("Open Privacy Settings", action: EngineErrorBanner.openMicrophonePrivacySettings)
                                .font(.caption2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.orange.opacity(0.15))
                        .cornerRadius(6)
                    }

                    // Acoustic Feedback Warning
                    if manager.hasAcousticFeedbackRisk {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "speaker.wave.3.fill")
                                .foregroundColor(.yellow)
                                .font(.caption)
                            Text("Built-in Mic & Speakers selected — use headphones to avoid feedback.")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(8)
                        .background(Color.yellow.opacity(0.12))
                        .cornerRadius(6)
                    }

                    // Engine Switcher
                    Button(action: {
                        if manager.isRunning {
                            manager.stopEngine()
                        } else {
                            manager.startEngine()
                        }
                    }) {
                        HStack {
                            Image(systemName: manager.isRunning ? "stop.fill" : "play.fill")
                            Text(manager.isRunning ? "Stop Engine" : (manager.engineState == .starting ? "Starting..." : "Start Engine"))
                                .font(.system(.body, design: .default).weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(manager.isRunning ? Color.red.opacity(0.85) : (manager.isBusy ? Color.gray.opacity(0.5) : Color.green.opacity(0.85)))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(manager.isBusy || !manager.hasAnySupportedPlugin)
                    // ⌃Space lives in the Engine menu so it still works while the sidebar is collapsed.
                    .accessibilityLabel(manager.isRunning ? "Stop Audio Engine" : "Start Audio Engine")
                    .accessibilityHint("Press Ctrl+Space to toggle audio engine")

                    Text(manager.statusMessage)
                        .font(.caption2)
                        .foregroundColor(manager.engineState.isError ? .red : .secondary)
                        .italic()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)

                    Divider()

                    // Device Selection
                    VStack(alignment: .leading, spacing: 12) {
                        Text("AUDIO ROUTING")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Input Device")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Picker("", selection: $manager.selectedInputDevice) {
                                Text("None").tag(nil as AudioDevice?)
                                ForEach(manager.availableDevices.filter { $0.inputChannels > 0 }, id: \.self) { dev in
                                    Text(dev.name).tag(dev as AudioDevice?)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Input Channel")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Picker("", selection: $manager.selectedInputChannel) {
                                if let channels = manager.selectedInputDevice?.inputChannels, channels > 0 {
                                    ForEach(0..<channels, id: \.self) { ch in
                                        Text("Channel \(ch + 1)").tag(ch)
                                    }
                                } else {
                                    Text("No channels").tag(0)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Output Device")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Picker("", selection: $manager.selectedOutputDevice) {
                                Text("None").tag(nil as AudioDevice?)
                                ForEach(manager.availableDevices.filter { $0.outputChannels > 0 }, id: \.self) { dev in
                                    Text(dev.name).tag(dev as AudioDevice?)
                                }
                            }
                            .labelsHidden()
                        }
                    }

                    Divider()

                    // MIDI Input & Monitor
                    MIDIControlView(
                        midiManager: manager.midiManager,
                        isEngineRunning: manager.isRunning,
                        canStartEngine: !manager.isBusy && manager.hasAnySupportedPlugin,
                        onStartEngine: { manager.startEngine() },
                        isMonitorPresented: $isMIDIMonitorPresented
                    )

                    Divider()

                    // Settings (Buffer / Latency)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PERFORMANCE")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Buffer Size (Latency)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Picker("", selection: $manager.selectedBufferSize) {
                                ForEach(bufferSizeOptions, id: \.self) { size in
                                    if AudioEngineManager.availableBufferSizes.contains(size) {
                                        Text("\(size) Samples").tag(size)
                                    } else {
                                        Text("\(size) Samples (Hardware)").tag(size)
                                    }
                                }
                            }
                            .labelsHidden()
                        }

                        if let latencyMs = manager.estimatedRoundTripLatencyMs {
                            let sampleRateKhz = Int((manager.selectedOutputDevice?.sampleRate ?? 48000) / 1000)
                            Text(String(format: "Est. Round-Trip: %.1f ms (%d kHz)", latencyMs, sampleRateKhz))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        Toggle("Bypass Plugin", isOn: $manager.isBypassed)
                            .toggleStyle(CheckboxToggleStyle())
                            .font(.body)
                    }

                    Divider()

                    // Isolated 30 Hz VU Meters
                    LevelMeterView(model: manager.meterModel)
                }
                .frame(width: 250)
                .padding(20)
            }
            // Keep scrolled content from drawing up under the window's title bar.
            .clipped()

            Divider()

            // Panic / Mute button, outside the scroll view so it is always reachable
            Button(action: {
                manager.stopEngine()
            }) {
                Text("PANIC (MUTE ALL)")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.red)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(PlainButtonStyle())
            // ⌘. lives in the Engine menu so it still works while the sidebar is collapsed.
            .help("Stop the engine and mute all audio (⌘.)")
            .accessibilityLabel("Panic: Immediately Stop Engine and Mute All Audio")
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: Self.sidebarWidth)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(NSColor.windowBackgroundColor))
        .layoutPriority(1)
    }

    /// The hosted plugin's editor, or a placeholder while it loads or when it is unavailable.
    private var editor: some View {
        VStack(spacing: 0) {
            if !manager.hasAnySupportedPlugin {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.orange)
                    Text("No Supported Line 6 Plugin Found")
                        .font(.title.weight(.bold))
                    Text("Pluck requires Line 6 Helix Native or Helix Stadium Native (Audio Unit) to function. Install either plugin and click Rescan Plugins.")
                        .font(.body)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    Button("Rescan Plugins") {
                        manager.rescanPlugins()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let unit = manager.activeUnit {
                // The sidebar carries engine errors, so they move here while it is collapsed.
                if isSidebarCollapsed, let message = manager.engineErrorMessage {
                    EngineErrorBanner(
                        message: message,
                        offersPrivacySettings: manager.micPermissionDenied,
                        showSidebar: { isSidebarCollapsed = false }
                    )
                } else if isSidebarCollapsed, manager.showsResumeHint {
                    ResumeHintBanner(message: manager.statusMessage, dismiss: manager.dismissResumeHint)
                }
                // A first launch fits the window to the editor plus whatever sidebar is showing.
                AUViewRepresentable(
                    audioUnit: unit,
                    minimumEditorSize: editorMinSize,
                    sidebarWidth: isSidebarCollapsed ? 0 : Self.sidebarWidth + 1
                )
                    .id(ObjectIdentifier(unit))
            } else if case .error(let message) = manager.engineState {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.red)
                    Text("Audio Configuration Error")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                    Button("Retry") {
                        manager.retryLoadingPlugin()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack {
                    ProgressView()
                        .scaleEffect(1.5)
                        .padding(.bottom, 10)
                    Text(manager.statusMessage)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // No minWidth or clipping here: the window's minimum width already keeps the editor at
        // least its plugin's minimum, and the editor host clips the plugin view itself. With
        // both modifiers, the title-bar part of the sidebar and divider stopped animating and
        // jumped into place after the sidebar slide.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.underPageBackgroundColor))
    }
}

/// Engine error shown above the plugin editor, with the actions that lead to a fix.
/// VoiceOver announces the message when the banner appears or its text changes.
struct EngineErrorBanner: View {
    let message: String
    /// Whether the error is a missing microphone permission, which System Settings can grant.
    let offersPrivacySettings: Bool
    let showSidebar: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.red)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if offersPrivacySettings {
                Button("Open Privacy Settings", action: Self.openMicrophonePrivacySettings)
            }
            Button("Show Sidebar", action: showSidebar)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.15))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio Engine Error")
        .onAppear { Self.announce(message) }
        .onChange(of: message) { Self.announce($0) }
    }

    static func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    static func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }
}

/// Prompt shown above the plugin editor after a plugin switch stopped the engine, which never restarts by itself.
struct ResumeHintBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundColor(.accentColor)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", action: dismiss)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.15))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Engine Stopped")
        .onAppear { EngineErrorBanner.announce(message) }
    }
}

/// Puts the sidebar and engine toggles, and the plugin switcher when both plugins are
/// installed, in the window's title bar, without the Liquid Glass capsule that macOS 26 and
/// later draw behind toolbar items, so the buttons stay flat.
private struct TitleBarToolbar: ViewModifier {
    @Binding var isSidebarCollapsed: Bool
    @ObservedObject var manager: AudioEngineManager

    func body(content: Content) -> some View {
        // Toolbar builders can't branch on availability before macOS 13, so branch here.
        if #available(macOS 26.0, *) {
            content.toolbar {
                ToolbarItemGroup(placement: .navigation) { buttons }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .principal) { pluginSwitcher }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            content.toolbar {
                ToolbarItemGroup(placement: .navigation) { buttons }
                ToolbarItem(placement: .principal) { pluginSwitcher }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        SidebarToggleButton(isCollapsed: $isSidebarCollapsed)
        EngineToggleButton(manager: manager)
    }

    // Toolbar builders can't branch before macOS 13, so the condition lives inside the item.
    @ViewBuilder private var pluginSwitcher: some View {
        if manager.canSwitchPlugins {
            PluginSwitcherButtons(manager: manager)
        }
    }
}
