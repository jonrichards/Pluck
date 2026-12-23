import Foundation
import AVFoundation
import AudioToolbox
import CoreMIDI
import CoreAudioKit
import AppKit
import os

/// User-selected MIDI input routing mode persisted in `UserDefaults`.
public enum MIDISelection: Equatable, Hashable, Sendable {
    case allDevices
    case virtualPort
    case device(uniqueID: MIDIUniqueID, name: String)
    case off

    public var displayName: String {
        switch self {
        case .allDevices:
            return "All Devices"
        case .virtualPort:
            return "Pluck (Virtual)"
        case .device(_, let name):
            return name
        case .off:
            return "Off"
        }
    }
}

/// Whether MIDI currently reaches the hosted Audio Unit, as reported by `MIDISink`.
public enum MIDIForwardingState: Equatable, Sendable {
    case off
    case engineStopped
    case noPluginMIDI
    case forwarding

    /// Wording used in `Help → Copy Audio Diagnostics`.
    public var diagnosticsLabel: String {
        switch self {
        case .off: return "Off"
        case .engineStopped: return "Paused (Engine Stopped)"
        case .noPluginMIDI: return "No Plugin MIDI Block"
        case .forwarding: return "Active"
        }
    }
}

/// Visual state for the sidebar MIDI activity dot.
public enum MIDILEDState: Equatable, Sendable {
    case idle
    case forwarded
    case engineStopped
}

/// Human-readable MIDI event entry shown in the sidebar pill and MIDI Monitor popover.
public struct MIDIMonitorEntry: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let timestamp: Date
    public let sourceName: String
    public let message: MIDIMessage
    public let delivery: MIDIDeliveryStatus

    public var formattedTimestamp: String {
        Self.timeFormatter.string(from: timestamp)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

/// Thread-safe bridge between real-time CoreMIDI callbacks and the active Audio Unit's MIDI schedule block.
///
/// Holding `UnfairLock` across the `<1 µs` lock-free `scheduleMIDIEventBlock` invocation ensures
/// `clearScheduleBlock()` on `audioQueue` cannot race with or tear down an AU mid-delivery.
final class MIDISink: @unchecked Sendable {
    private let lock = UnfairLock()
    private var scheduleBlock: AUScheduleMIDIEventBlock?
    private var isEngineRunning: Bool = false
    private var acceptHardware: Bool = true
    private var acceptVirtual: Bool = true

    func setEngineActive(scheduleBlock: AUScheduleMIDIEventBlock?) {
        lock.withLock {
            self.scheduleBlock = scheduleBlock
            self.isEngineRunning = true
        }
    }

    func clearEngineActive() {
        lock.withLock {
            self.scheduleBlock = nil
            self.isEngineRunning = false
        }
    }

    func setRouting(acceptHardware: Bool, acceptVirtual: Bool) {
        lock.withLock {
            self.acceptHardware = acceptHardware
            self.acceptVirtual = acceptVirtual
        }
    }

    func forwardingState() -> MIDIForwardingState {
        lock.withLock {
            if !acceptHardware && !acceptVirtual {
                return .off
            }
            if !isEngineRunning {
                return .engineStopped
            }
            return scheduleBlock != nil ? .forwarding : .noPluginMIDI
        }
    }

    /// Delivers a parsed MIDI 1.0 Channel Voice message to the Audio Unit if active and unmuted.
    func deliver(_ message: MIDIMessage, origin: MIDISourceOrigin) -> MIDIDeliveryStatus {
        lock.withLock {
            switch origin {
            case .hardware:
                guard acceptHardware else { return .muted }
            case .virtualPort:
                guard acceptVirtual else { return .muted }
            case .testSender:
                break
            }

            guard isEngineRunning else { return .engineStopped }
            guard let block = scheduleBlock else { return .noPluginMIDI }

            var bytes: (UInt8, UInt8, UInt8) = (message.status, message.data1, message.data2)
            withUnsafeBytes(of: &bytes) { rawBuffer in
                if let basePtr = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    block(AUEventSampleTimeImmediate, 0, Int(message.byteCount), basePtr)
                }
            }
            return .forwarded
        }
    }
}

/// Isolated observable model for live MIDI indicator and Monitor popover updates.
/// Kept separate from `MIDIManager` so rapid expression-pedal sweeps do not re-render `ContentView`.
@MainActor
public final class MIDIActivityModel: ObservableObject {
    public static let maxHistoryCount = 50

    @Published public private(set) var lastEvent: MIDIMonitorEntry? = nil
    @Published public private(set) var recentEvents: [MIDIMonitorEntry] = []
    @Published public private(set) var activeLEDState: MIDILEDState = .idle

    public init() {}

    func record(entries: [MIDIMonitorEntry], shouldBlink: Bool) {
        guard !entries.isEmpty else { return }
        if let latest = entries.last {
            lastEvent = latest
            if shouldBlink {
                switch latest.delivery {
                case .forwarded:
                    activeLEDState = .forwarded
                case .engineStopped, .noPluginMIDI:
                    activeLEDState = .engineStopped
                case .muted:
                    break
                }
            }
        }
        // Newest-first keeps live updates pinned to the top of the Monitor list.
        var updated = Array(entries.reversed())
        updated.append(contentsOf: recentEvents)
        if updated.count > Self.maxHistoryCount {
            updated.removeLast(updated.count - Self.maxHistoryCount)
        }
        recentEvents = updated
    }

    func fadeLED() {
        if activeLEDState != .idle {
            activeLEDState = .idle
        }
    }

    public func clear() {
        lastEvent = nil
        recentEvents = []
        activeLEDState = .idle
    }

    public func formatLogForCopy() -> String {
        guard !recentEvents.isEmpty else { return "No MIDI events captured." }
        return recentEvents.reversed().map { entry in
            let hintSuffix = entry.message.helixHint.map { " (\($0))" } ?? ""
            return "[\(entry.formattedTimestamp)] [\(entry.sourceName)] \(entry.message.shortDescription)\(hintSuffix) — \(entry.delivery.label)"
        }.joined(separator: "\n")
    }
}

/// Cancels a `DispatchSourceUserDataOr` automatically on deallocation without MainActor isolation issues.
private final class WakeSourceToken: @unchecked Sendable {
    let source: DispatchSourceUserDataOr

    init(source: DispatchSourceUserDataOr) {
        self.source = source
    }

    func signal() {
        source.or(data: 1)
    }

    deinit {
        source.cancel()
    }
}

/// Manages CoreMIDI source discovery, virtual `"Pluck"` destination, hot-plug reconnection,
/// AU MIDI forwarding, Bluetooth MIDI pairing, and coalesced Monitor UI updates.
@MainActor
public final class MIDIManager: ObservableObject {
    public static let virtualPortName = "Pluck"

    public let activityModel = MIDIActivityModel()

    @Published public private(set) var availableSources: [MIDISource] = []
    @Published public private(set) var virtualPortReady: Bool = false
    @Published public private(set) var clientReady: Bool = false
    /// Live forwarding state for the Monitor badge; updated on routing and engine changes.
    @Published public private(set) var forwardingState: MIDIForwardingState = .engineStopped

    @Published public var selection: MIDISelection = .allDevices {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            persistSelection(selection)
            applyRouting()
        }
    }

    /// Returns the saved specific device if it is not currently connected, so the picker
    /// can display `<Name> (Disconnected)` without losing the user's preference.
    public var disconnectedSelectedDevice: (uniqueID: MIDIUniqueID, name: String)? {
        guard case .device(let uid, let name) = selection else { return nil }
        if findMatchingSource(uniqueID: uid, name: name, in: availableSources) == nil {
            return (uid, name)
        }
        return nil
    }

    /// Injectable presenter for the Bluetooth MIDI window (used in unit tests to avoid CoreBluetooth).
    var bluetoothWindowPresenter: (@MainActor () -> Void)? = nil

    private enum Keys {
        static let selectionMode = "pluck.midiSelectionMode"
        static let selectedSourceUniqueID = "pluck.midiSelectedSourceUniqueID"
        static let selectedSourceName = "pluck.midiSelectedSourceName"
    }

    private let hardware: MIDIHardwareProviding
    private let userDefaults: UserDefaults
    private let sink = MIDISink()
    private let ringBuffer = MIDIEventsRingBuffer(capacity: 64)
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "MIDI")

    private var wakeToken: WakeSourceToken?
    private var bluetoothWindowController: CABTLEMIDIWindowController?
    private var isInitialized = false
    private var isActivated = false
    private var isSuppressingDidSet = false
    private var nextEntryID: UInt64 = 1
    private var drainScratch: [MIDIRawEvent] = []
    private var lastDrainUptime: TimeInterval = 0
    private var throttleWorkItem: DispatchWorkItem?
    private var ledFadeWorkItem: DispatchWorkItem?
    private var setupDebounceWorkItem: DispatchWorkItem?

    public convenience init() {
        self.init(hardware: SystemMIDIHardware(), userDefaults: .standard)
    }

    init(hardware: MIDIHardwareProviding, userDefaults: UserDefaults = .standard) {
        self.hardware = hardware
        self.userDefaults = userDefaults
        self.selection = Self.loadPersistedSelection(from: userDefaults)
        self.isInitialized = true
        applySinkRouting()
    }

    // MARK: - Lifecycle

    /// Starts CoreMIDI monitoring, creates the `"Pluck"` virtual port, and connects matching sources.
    public func activate() {
        guard !isActivated else { return }
        isActivated = true

        let wakeSource = DispatchSource.makeUserDataOrSource(queue: .main)
        wakeSource.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleWakeupOnMain()
            }
        }
        wakeSource.resume()
        let token = WakeSourceToken(source: wakeSource)
        self.wakeToken = token

        let sinkRef = self.sink
        let bufferRef = self.ringBuffer

        let result = hardware.start(
            virtualPortName: Self.virtualPortName,
            onSetupChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleSetupRefresh()
                }
            },
            onHardwareMessage: { endpointRef, uniqueID, message in
                let delivery = sinkRef.deliver(message, origin: .hardware)
                let raw = MIDIRawEvent(
                    timestamp: CFAbsoluteTimeGetCurrent(),
                    origin: .hardware,
                    endpointRef: endpointRef,
                    sourceUniqueID: uniqueID,
                    message: message,
                    delivery: delivery
                )
                bufferRef.append(raw)
                token.signal()
            },
            onVirtualMessage: { message in
                let delivery = sinkRef.deliver(message, origin: .virtualPort)
                let raw = MIDIRawEvent(
                    timestamp: CFAbsoluteTimeGetCurrent(),
                    origin: .virtualPort,
                    endpointRef: 0,
                    sourceUniqueID: 0,
                    message: message,
                    delivery: delivery
                )
                bufferRef.append(raw)
                token.signal()
            }
        )

        self.clientReady = result.clientReady
        self.virtualPortReady = result.virtualPortReady

        refreshSources()
    }

    /// Tears down CoreMIDI ports and virtual destination cleanly on app termination.
    public func stop() {
        setupDebounceWorkItem?.cancel()
        setupDebounceWorkItem = nil
        throttleWorkItem?.cancel()
        throttleWorkItem = nil
        ledFadeWorkItem?.cancel()
        ledFadeWorkItem = nil
        wakeToken = nil
        sink.clearEngineActive()
        hardware.stop()
        isActivated = false
        clientReady = false
        virtualPortReady = false
        syncForwardingState()
    }

    private func syncForwardingState() {
        let state = sink.forwardingState()
        if forwardingState != state {
            forwardingState = state
        }
    }

    // MARK: - Audio Engine Bridge (nonisolated for audioQueue)

    /// Installs the active Audio Unit's MIDI schedule block once the audio engine has started.
    nonisolated func attachAudioUnitSink(_ scheduleBlock: AUScheduleMIDIEventBlock?) {
        sink.setEngineActive(scheduleBlock: scheduleBlock)
        Task { @MainActor [weak self] in self?.syncForwardingState() }
    }

    /// Clears the Audio Unit MIDI schedule block before tearing down the audio engine.
    nonisolated func detachAudioUnitSink() {
        sink.clearEngineActive()
        Task { @MainActor [weak self] in self?.syncForwardingState() }
    }

    // MARK: - Debugging & Setup Actions

    /// Sends a test MIDI message directly into the loaded Audio Unit and records it in the Monitor log.
    @discardableResult
    public func sendTestMessage(_ message: MIDIMessage) -> MIDIDeliveryStatus {
        let delivery = sink.deliver(message, origin: .testSender)
        let raw = MIDIRawEvent(
            timestamp: CFAbsoluteTimeGetCurrent(),
            origin: .testSender,
            endpointRef: 0,
            sourceUniqueID: 0,
            message: message,
            delivery: delivery
        )
        ringBuffer.append(raw)
        drainEventsOnMain()
        return delivery
    }

    /// Sends Helix Next Snapshot (`CC 69 = 8`) on the specified channel (1...16).
    @discardableResult
    public func sendNextSnapshotTest(channel: Int = 1) -> MIDIDeliveryStatus {
        sendTestMessage(.controlChange(channel: channel, controller: 69, value: 8))
    }

    /// Sends Helix Previous Snapshot (`CC 69 = 9`) on the specified channel (1...16).
    @discardableResult
    public func sendPrevSnapshotTest(channel: Int = 1) -> MIDIDeliveryStatus {
        sendTestMessage(.controlChange(channel: channel, controller: 69, value: 9))
    }

    /// Opens Apple's built-in macOS Bluetooth LE MIDI pairing window.
    public func showBluetoothMIDIWindow() {
        if let presenter = bluetoothWindowPresenter {
            presenter()
            return
        }
        if bluetoothWindowController == nil {
            bluetoothWindowController = CABTLEMIDIWindowController()
        }
        bluetoothWindowController?.showWindow(nil)
        bluetoothWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    /// Opens macOS Audio MIDI Setup as a fallback for IAC Driver or advanced MIDI studio routing.
    public func openAudioMIDISetup() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
        NSWorkspace.shared.open(url)
    }

    /// Formats a MIDI status summary for `Help → Copy Audio Diagnostics`.
    public func buildDiagnosticsSection() -> String {
        let counts = ringBuffer.snapshotCounts()
        let sourceList: String
        if availableSources.isEmpty {
            sourceList = "None"
        } else {
            sourceList = availableSources.map { "\($0.name) [uid=\($0.uniqueID)]" }.joined(separator: ", ")
        }
        let lastSummary = activityModel.lastEvent.map {
            "[\($0.sourceName)] \($0.message.shortDescription) (\($0.delivery.label))"
        } ?? "None"

        return """
        - MIDI Selection: \(selection.displayName)\(disconnectedSelectedDevice != nil ? " (Disconnected)" : "")
        - MIDI Forwarding: \(sink.forwardingState().diagnosticsLabel)
        - MIDI Virtual Port ('\(Self.virtualPortName)'): \(virtualPortReady ? "Active" : "Unavailable")
        - MIDI Sources (\(availableSources.count)): \(sourceList)
        - MIDI Counts: received=\(counts.received), forwarded=\(counts.forwarded), stopped=\(counts.droppedStopped), muted=\(counts.droppedMuted), noSink=\(counts.droppedNoSink)
        - Last MIDI Event: \(lastSummary)
        """
    }

    // MARK: - Discovery & Routing

    /// Re-enumerates connected CoreMIDI sources and updates port connections without touching audio.
    public func refreshSources() {
        let fresh = hardware.listSources()
        availableSources = fresh

        // Keep saved device selection synced when matched by displayName (e.g., cheap uniqueID == 0 cables).
        if case .device(let savedUID, let savedName) = selection,
           let matched = findMatchingSource(uniqueID: savedUID, name: savedName, in: fresh),
           (matched.uniqueID != savedUID || matched.name != savedName) {
            isSuppressingDidSet = true
            selection = .device(uniqueID: matched.uniqueID, name: matched.name)
            persistSelection(selection)
            isSuppressingDidSet = false
        }

        applyRouting()
    }

    private func scheduleSetupRefresh() {
        setupDebounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshSources()
            }
        }
        setupDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: item)
    }

    private func applyRouting() {
        applySinkRouting()
        switch selection {
        case .allDevices:
            hardware.connect(sources: availableSources)
        case .virtualPort, .off:
            hardware.connect(sources: [])
        case .device(let uid, let name):
            let match = findMatchingSource(uniqueID: uid, name: name, in: availableSources)
            hardware.connect(sources: match.map { [$0] } ?? [])
        }
        if selection == .off {
            activityModel.fadeLED()
        }
    }

    /// Updates which origins the sink accepts for the current selection and republishes the badge state.
    private func applySinkRouting() {
        switch selection {
        case .allDevices:
            sink.setRouting(acceptHardware: true, acceptVirtual: true)
        case .virtualPort:
            sink.setRouting(acceptHardware: false, acceptVirtual: true)
        case .device:
            sink.setRouting(acceptHardware: true, acceptVirtual: false)
        case .off:
            sink.setRouting(acceptHardware: false, acceptVirtual: false)
        }
        syncForwardingState()
    }

    /// Matches a saved device by non-zero `uniqueID` first, falling back to exact display name.
    private func findMatchingSource(uniqueID: MIDIUniqueID, name: String, in sources: [MIDISource]) -> MIDISource? {
        if uniqueID != 0, let byUID = sources.first(where: { $0.uniqueID == uniqueID }) {
            return byUID
        }
        return sources.first(where: { $0.name == name })
    }

    // MARK: - Coalesced UI Drain (0 Hz idle, ≤ 20 Hz during bursts)

    private func handleWakeupOnMain() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastDrainUptime
        let minInterval: TimeInterval = 0.05 // 20 Hz ceiling

        if elapsed >= minInterval {
            throttleWorkItem?.cancel()
            throttleWorkItem = nil
            drainEventsOnMain()
        } else if throttleWorkItem == nil {
            let delay = max(0.005, minInterval - elapsed)
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.throttleWorkItem = nil
                    self.drainEventsOnMain()
                }
            }
            throttleWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func drainEventsOnMain() {
        lastDrainUptime = ProcessInfo.processInfo.systemUptime
        ringBuffer.drain(into: &drainScratch)
        guard !drainScratch.isEmpty else { return }

        var entries: [MIDIMonitorEntry] = []
        entries.reserveCapacity(drainScratch.count)

        for raw in drainScratch {
            let sourceName = resolveSourceName(for: raw)
            let entry = MIDIMonitorEntry(
                id: nextEntryID,
                timestamp: Date(timeIntervalSinceReferenceDate: raw.timestamp),
                sourceName: sourceName,
                message: raw.message,
                delivery: raw.delivery
            )
            nextEntryID &+= 1
            entries.append(entry)
        }

        let shouldBlink = selection != .off
        activityModel.record(entries: entries, shouldBlink: shouldBlink)

        if shouldBlink && entries.contains(where: { $0.delivery != .muted }) {
            ledFadeWorkItem?.cancel()
            let fade = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.activityModel.fadeLED()
                }
            }
            ledFadeWorkItem = fade
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: fade)
        }
    }

    private func resolveSourceName(for raw: MIDIRawEvent) -> String {
        switch raw.origin {
        case .virtualPort:
            return "\(Self.virtualPortName) (Virtual)"
        case .testSender:
            return "Test MIDI"
        case .hardware:
            if raw.endpointRef != 0,
               let byEndpoint = availableSources.first(where: { $0.endpointRef == raw.endpointRef }) {
                return byEndpoint.name
            }
            if raw.sourceUniqueID != 0,
               let byUID = availableSources.first(where: { $0.uniqueID == raw.sourceUniqueID }) {
                return byUID.name
            }
            return "MIDI Device"
        }
    }

    // MARK: - Persistence

    private func persistSelection(_ sel: MIDISelection) {
        switch sel {
        case .allDevices:
            userDefaults.set("all", forKey: Keys.selectionMode)
        case .virtualPort:
            userDefaults.set("virtual", forKey: Keys.selectionMode)
        case .device(let uid, let name):
            userDefaults.set("device", forKey: Keys.selectionMode)
            userDefaults.set(Int(uid), forKey: Keys.selectedSourceUniqueID)
            userDefaults.set(name, forKey: Keys.selectedSourceName)
        case .off:
            userDefaults.set("off", forKey: Keys.selectionMode)
        }
    }

    private static func loadPersistedSelection(from defaults: UserDefaults) -> MIDISelection {
        guard let mode = defaults.string(forKey: Keys.selectionMode) else {
            return .allDevices
        }
        switch mode {
        case "all":
            return .allDevices
        case "virtual":
            return .virtualPort
        case "off":
            return .off
        case "device":
            let uid = MIDIUniqueID(defaults.object(forKey: Keys.selectedSourceUniqueID) as? Int ?? 0)
            let name = defaults.string(forKey: Keys.selectedSourceName) ?? ""
            guard !name.isEmpty else { return .allDevices }
            return .device(uniqueID: uid, name: name)
        default:
            return .allDevices
        }
    }
}
