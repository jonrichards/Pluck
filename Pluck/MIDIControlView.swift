import SwiftUI
import AppKit

/// Compact 2-row MIDI section for Pluck's sidebar, keeping the default 760 pt window scroll-free.
struct MIDIControlView: View {
    @ObservedObject var midiManager: MIDIManager
    let isEngineRunning: Bool
    let canStartEngine: Bool
    let onStartEngine: () -> Void
    @Binding var isMonitorPresented: Bool

    /// Plain-English explanation of the current input choice for people new to MIDI.
    private var selectionHelp: String {
        switch midiManager.selection {
        case .allDevices:
            return "Listening to every connected MIDI device and to the virtual 'Pluck' port."
        case .virtualPort:
            return "Only MIDI sent from other apps (DAW, backing tracks) to the virtual 'Pluck' port. Hardware pedals are ignored."
        case .device(_, let name):
            return "Only MIDI from \(name). The virtual 'Pluck' port is ignored."
        case .off:
            return "MIDI input is off. Nothing is sent to Helix."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("MIDI")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.secondary)

                Spacer(minLength: 4)

                MIDIActivityPillView(
                    activity: midiManager.activityModel,
                    isMuted: midiManager.selection == .off,
                    isEngineRunning: isEngineRunning,
                    onTap: { isMonitorPresented.toggle() }
                )
            }

            Picker("", selection: $midiManager.selection) {
                Text("All Devices").tag(MIDISelection.allDevices)
                Text("Pluck (Virtual)").tag(MIDISelection.virtualPort)
                if !midiManager.availableSources.isEmpty {
                    Divider()
                    ForEach(midiManager.availableSources) { source in
                        Text(source.name)
                            .tag(MIDISelection.device(uniqueID: source.uniqueID, name: source.name))
                    }
                }
                if let disconnected = midiManager.disconnectedSelectedDevice {
                    Divider()
                    Text("\(disconnected.name) (Disconnected)")
                        .tag(MIDISelection.device(uniqueID: disconnected.uniqueID, name: disconnected.name))
                }
                Divider()
                Text("Off").tag(MIDISelection.off)
            }
            .labelsHidden()
            .accessibilityLabel("MIDI Input Source")
            .help(selectionHelp)
        }
        .popover(isPresented: $isMonitorPresented, arrowEdge: .trailing) {
            MIDIMonitorPopover(
                midiManager: midiManager,
                activity: midiManager.activityModel,
                isEngineRunning: isEngineRunning,
                canStartEngine: canStartEngine,
                onStartEngine: onStartEngine
            )
        }
    }
}

/// Isolated subview observing `MIDIActivityModel` so rapid expression-pedal sweeps
/// only re-render this small pill rather than the entire sidebar or AU editor.
private struct MIDIActivityPillView: View {
    @ObservedObject var activity: MIDIActivityModel
    let isMuted: Bool
    let isEngineRunning: Bool
    let onTap: () -> Void

    private var dotColor: Color {
        if isMuted {
            return Color.secondary.opacity(0.25)
        }
        switch activity.activeLEDState {
        case .forwarded:
            return .green
        case .engineStopped:
            return .orange
        case .idle:
            return Color.secondary.opacity(0.4)
        }
    }

    private var labelText: String {
        if isMuted {
            return "Muted"
        }
        if let last = activity.lastEvent {
            return last.message.shortDescription
        }
        return "Monitor"
    }

    private var tooltipText: String {
        if isMuted {
            return "MIDI input is off — click to open MIDI Monitor"
        }
        if let last = activity.lastEvent {
            var text = last.message.detailTooltip
            if last.delivery == .engineStopped || !isEngineRunning {
                text += " (Engine stopped — start engine to send to Helix)"
            }
            return text + " · Click to open MIDI Monitor"
        }
        if isEngineRunning {
            return "Listening for MIDI (Virtual 'Pluck' ready) — click to open MIDI Monitor"
        }
        return "Monitoring MIDI (Engine stopped — start engine to send to Helix) — click to open MIDI Monitor"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                Text(labelText)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(isMuted ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(4)
        }
        .buttonStyle(PlainButtonStyle())
        .help(tooltipText)
        .accessibilityLabel("MIDI Monitor: \(labelText)")
    }
}

/// Interactive MIDI Monitor popover with rolling log, Test MIDI controls, and Bluetooth MIDI pairing.
struct MIDIMonitorPopover: View {
    @ObservedObject var midiManager: MIDIManager
    @ObservedObject var activity: MIDIActivityModel
    let isEngineRunning: Bool
    let canStartEngine: Bool
    let onStartEngine: () -> Void

    private enum CustomMessageKind: String, CaseIterable, Identifiable {
        case cc = "CC"
        case pc = "PC"
        var id: String { rawValue }
    }

    @State private var testChannel: Int = 1
    @State private var customKind: CustomMessageKind = .cc
    @State private var customNumberText: String = "69"
    @State private var customValueText: String = "0"
    @State private var copiedFeedback: Bool = false

    private var statusBadge: (text: String, color: Color) {
        if let disconnected = midiManager.disconnectedSelectedDevice {
            return ("\(disconnected.name) Disconnected", .orange)
        }
        switch midiManager.forwardingState {
        case .off:
            return ("Muted", .secondary)
        case .engineStopped:
            return ("Engine Stopped", .orange)
        case .noPluginMIDI:
            return ("Plugin Not Accepting MIDI", .orange)
        case .forwarding:
            return ("Forwarding · \(midiManager.selection.displayName)", .green)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Text("MIDI Monitor")
                    .font(.headline)
                    .fixedSize()

                Text(statusBadge.text)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusBadge.color.opacity(0.18))
                    .foregroundColor(statusBadge.color)
                    .cornerRadius(4)

                Spacer(minLength: 4)

                Button("Clear") {
                    activity.clear()
                }
                .font(.caption)
                .fixedSize()
                .disabled(activity.recentEvents.isEmpty)

                Button(copiedFeedback ? "Copied" : "Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activity.formatLogForCopy(), forType: .string)
                    copiedFeedback = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        copiedFeedback = false
                    }
                }
                .font(.caption)
                .fixedSize()
                .disabled(activity.recentEvents.isEmpty)
            }

            // Connection & Bluetooth MIDI tools
            HStack(spacing: 8) {
                Button {
                    midiManager.showBluetoothMIDIWindow()
                } label: {
                    Label("Bluetooth MIDI…", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption)
                }

                Button("Audio MIDI Setup…") {
                    midiManager.openAudioMIDISetup()
                }
                .font(.caption)

                Spacer()

                Text(midiManager.virtualPortReady ? "Virtual 'Pluck' ready" : "Virtual port offline")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Divider()

            // Test MIDI section
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TEST MIDI")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)
                    Spacer()
                    if !isEngineRunning {
                        Button(action: onStartEngine) {
                            Label("Start Engine", systemImage: "play.fill")
                                .font(.caption)
                        }
                        .disabled(!canStartEngine)
                        .help("Start the audio engine so MIDI reaches Helix")
                    }
                }

                HStack(spacing: 8) {
                    Button("Prev Snapshot (CC 69)") {
                        midiManager.sendPrevSnapshotTest(channel: testChannel)
                    }
                    .font(.caption)
                    .disabled(!isEngineRunning)

                    Button("Next Snapshot (CC 69)") {
                        midiManager.sendNextSnapshotTest(channel: testChannel)
                    }
                    .font(.caption)
                    .disabled(!isEngineRunning)
                }

                HStack(spacing: 6) {
                    Text("Ch")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Picker("", selection: $testChannel) {
                        ForEach(1...16, id: \.self) { ch in
                            Text("\(ch)").tag(ch)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 54)

                    Picker("", selection: $customKind) {
                        ForEach(CustomMessageKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 58)

                    Text("#")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("0-127", text: $customNumberText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .frame(width: 48)

                    if customKind == .cc {
                        Text("Val")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextField("0-127", text: $customValueText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                            .frame(width: 48)
                    }

                    Spacer(minLength: 4)

                    Button("Send") {
                        sendCustomMessage()
                    }
                    .font(.caption)
                    .disabled(!isEngineRunning || customMessage == nil)
                    .help(customMessage == nil ? "Enter whole numbers from 0 to 127" : "Send this message to Helix")
                }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(6)

            // Beginner MIDI Learn tip
            Text("Tip: In Helix, right-click a stomp or knob → Bypass/Controller Assign → Learn, then press your pedal.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            // Rolling event log
            if activity.recentEvents.isEmpty {
                VStack(spacing: 6) {
                    Text("No MIDI messages yet")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text("Press a foot controller, send MIDI from another app to 'Pluck', or click a Test MIDI button above.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(activity.recentEvents) { entry in
                            monitorRow(entry)
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 220)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private func monitorRow(_ entry: MIDIMonitorEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.formattedTimestamp)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)

            Text(entry.sourceName)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 96, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.message.shortDescription)
                    .font(.system(.caption2, design: .monospaced))
                    .lineLimit(1)
                if let hint = entry.message.helixHint {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Text(entry.delivery.label)
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(deliveryColor(entry.delivery).opacity(0.18))
                .foregroundColor(deliveryColor(entry.delivery))
                .cornerRadius(3)
        }
        .padding(.vertical, 2)
        .help(entry.message.detailTooltip)
    }

    private func deliveryColor(_ status: MIDIDeliveryStatus) -> Color {
        switch status {
        case .forwarded:
            return .green
        case .engineStopped, .noPluginMIDI:
            return .orange
        case .muted:
            return .secondary
        }
    }

    /// Parses a 0…127 MIDI data value; `nil` for anything else so Send stays disabled.
    private static func parseDataByte(_ text: String) -> UInt8? {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), (0...127).contains(value) else {
            return nil
        }
        return UInt8(value)
    }

    private var customMessage: MIDIMessage? {
        guard let number = Self.parseDataByte(customNumberText) else { return nil }
        switch customKind {
        case .cc:
            guard let value = Self.parseDataByte(customValueText) else { return nil }
            return .controlChange(channel: testChannel, controller: number, value: value)
        case .pc:
            return .programChange(channel: testChannel, program: number)
        }
    }

    private func sendCustomMessage() {
        guard let message = customMessage else { return }
        midiManager.sendTestMessage(message)
    }
}
