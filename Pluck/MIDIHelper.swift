import Foundation
import CoreMIDI
import CoreFoundation
import os

/// macOS 12-compatible wrapper around `os_unfair_lock`.
/// Safe to share across threads; lock must not be copied by value.
final class UnfairLock: @unchecked Sendable {
    private let lockPtr: UnsafeMutablePointer<os_unfair_lock>

    init() {
        lockPtr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lockPtr.initialize(to: os_unfair_lock())
    }

    deinit {
        lockPtr.deinitialize(count: 1)
        lockPtr.deallocate()
    }

    @inline(__always)
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        return try body()
    }
}

/// Represents a connected CoreMIDI input source endpoint.
public struct MIDISource: Identifiable, Hashable, Sendable {
    public let endpointRef: MIDIEndpointRef
    public let uniqueID: MIDIUniqueID
    public let name: String

    public var id: String {
        if uniqueID != 0 {
            return "uid:\(uniqueID)"
        }
        return "ep:\(endpointRef):\(name)"
    }

    public init(endpointRef: MIDIEndpointRef, uniqueID: MIDIUniqueID, name: String) {
        self.endpointRef = endpointRef
        self.uniqueID = uniqueID
        self.name = name
    }
}

/// Origin category for an observed MIDI event.
public enum MIDISourceOrigin: UInt8, Equatable, Sendable {
    case hardware = 0
    case virtualPort = 1
    case testSender = 2
}

/// Delivery outcome for an incoming MIDI message.
public enum MIDIDeliveryStatus: UInt8, Equatable, Sendable {
    case forwarded = 0
    case engineStopped = 1
    case muted = 2
    case noPluginMIDI = 3

    public var label: String {
        switch self {
        case .forwarded:
            return "Forwarded"
        case .engineStopped:
            return "Engine stopped"
        case .muted:
            return "Muted"
        case .noPluginMIDI:
            return "No plugin MIDI"
        }
    }
}

/// Parsed MIDI 1.0 Channel Voice message (2 or 3 bytes).
public struct MIDIMessage: Equatable, Sendable {
    public let status: UInt8
    public let data1: UInt8
    public let data2: UInt8
    public let byteCount: UInt8

    /// MIDI channel in human 1...16 numbering.
    public var channel: Int {
        Int(status & 0x0F) + 1
    }

    /// High nibble of the status byte (e.g., `0xB0` for Control Change, `0xC0` for Program Change).
    public var statusType: UInt8 {
        status & 0xF0
    }

    /// Decodes a MIDI 1.0 Channel Voice message from raw bytes.
    /// Returns `nil` for non-Channel Voice bytes (Clock `0xF8`, Active Sensing `0xFE`, SysEx `0xF0`, etc.).
    public static func parse(status: UInt8, data1: UInt8, data2: UInt8) -> MIDIMessage? {
        let type = status & 0xF0
        switch type {
        case 0x80, 0x90, 0xA0, 0xB0, 0xE0:
            return MIDIMessage(status: status, data1: data1 & 0x7F, data2: data2 & 0x7F, byteCount: 3)
        case 0xC0, 0xD0:
            return MIDIMessage(status: status, data1: data1 & 0x7F, data2: 0, byteCount: 2)
        default:
            return nil
        }
    }

    /// Decodes a single 32-bit MIDI 1.0 UMP word (Message Type `0x2`).
    public static func parse(umpWord: UInt32) -> MIDIMessage? {
        let messageType = (umpWord >> 28) & 0x0F
        guard messageType == 0x2 else { return nil }
        let status = UInt8((umpWord >> 16) & 0xFF)
        let data1 = UInt8((umpWord >> 8) & 0xFF)
        let data2 = UInt8(umpWord & 0xFF)
        return parse(status: status, data1: data1, data2: data2)
    }

    /// Returns the number of 32-bit words occupied by a UMP message given its first word.
    public static func umpWordCount(forFirstWord word: UInt32) -> Int {
        let messageType = (word >> 28) & 0x0F
        switch messageType {
        case 0x0, 0x1, 0x2, 0x6, 0x7:
            return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA:
            return 2
        case 0xB, 0xC:
            return 3
        case 0x5, 0xD, 0xE, 0xF:
            return 4
        default:
            return 1
        }
    }

    /// Decodes all MIDI 1.0 Channel Voice messages in an array of UMP 32-bit words,
    /// properly skipping multi-word UMP packets (such as SysEx7/SysEx8/MIDI 2.0).
    public static func decodeUMPWords(_ words: [UInt32], handler: (MIDIMessage) -> Void) {
        var index = 0
        while index < words.count {
            let word = words[index]
            let step = umpWordCount(forFirstWord: word)
            if step == 1, let msg = parse(umpWord: word) {
                handler(msg)
            }
            index += max(1, step)
        }
    }

    /// Decodes all MIDI 1.0 Channel Voice messages in a CoreMIDI `MIDIEventList` (macOS 11+ safe).
    public static func decodeUMPList(_ eventListPtr: UnsafePointer<MIDIEventList>, handler: (MIDIMessage) -> Void) {
        let packetCount = Int(eventListPtr.pointee.numPackets)
        guard packetCount > 0,
              let packetOffset = MemoryLayout<MIDIEventList>.offset(of: \.packet),
              let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \.words) else {
            return
        }

        var packetPtr = UnsafeRawPointer(eventListPtr)
            .advanced(by: packetOffset)
            .assumingMemoryBound(to: MIDIEventPacket.self)

        for _ in 0..<packetCount {
            let wordCount = min(Int(packetPtr.pointee.wordCount), 64)
            let wordsBase = UnsafeRawPointer(packetPtr).advanced(by: wordsOffset)
            var index = 0
            while index < wordCount {
                var word: UInt32 = 0
                withUnsafeMutableBytes(of: &word) { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(start: wordsBase.advanced(by: index * 4), count: 4))
                }
                let step = umpWordCount(forFirstWord: word)
                if step == 1, let msg = parse(umpWord: word) {
                    handler(msg)
                }
                index += max(1, step)
            }
            packetPtr = UnsafePointer(MIDIEventPacketNext(packetPtr))
        }
    }

    /// Creates a Control Change message for human channel 1...16.
    public static func controlChange(channel: Int, controller: UInt8, value: UInt8) -> MIDIMessage {
        let ch = UInt8(max(1, min(16, channel)) - 1)
        return MIDIMessage(status: 0xB0 | ch, data1: controller & 0x7F, data2: value & 0x7F, byteCount: 3)
    }

    /// Creates a Program Change message for human channel 1...16.
    public static func programChange(channel: Int, program: UInt8) -> MIDIMessage {
        let ch = UInt8(max(1, min(16, channel)) - 1)
        return MIDIMessage(status: 0xC0 | ch, data1: program & 0x7F, data2: 0, byteCount: 2)
    }

    /// Compact human-readable readout for the sidebar pill and monitor list.
    public var shortDescription: String {
        switch statusType {
        case 0xB0:
            return "Ch \(channel) · CC \(data1) = \(data2)"
        case 0xC0:
            return "Ch \(channel) · PC \(data1)"
        case 0x90:
            if data2 == 0 {
                return "Ch \(channel) · Note \(Self.noteName(data1)) off"
            }
            return "Ch \(channel) · Note \(Self.noteName(data1)) (\(data2))"
        case 0x80:
            return "Ch \(channel) · Note \(Self.noteName(data1)) off"
        case 0xE0:
            let bend = (Int(data2) << 7) | Int(data1)
            return "Ch \(channel) · Bend \(bend)"
        case 0xD0:
            return "Ch \(channel) · Pressure \(data1)"
        case 0xA0:
            return "Ch \(channel) · Poly \(Self.noteName(data1)) = \(data2)"
        default:
            return String(format: "Ch %d · 0x%02X %d %d", channel, status, data1, data2)
        }
    }

    /// Suffix for Helix *hardware* default CCs that Helix Native does not act on by itself,
    /// so new users know to map them with MIDI Learn instead of assuming MIDI is broken.
    static let hardwareOnlyHintSuffix = " (hardware only — use Learn)"

    /// Line 6 Helix meaning when the message matches a known Helix CC or PC.
    /// Commands Helix Native responds to directly are plain; hardware-only defaults carry
    /// `hardwareOnlyHintSuffix`.
    public var helixHint: String? {
        switch statusType {
        case 0xC0:
            return "Helix Preset (PC \(data1))"
        case 0xB0:
            let hw = Self.hardwareOnlyHintSuffix
            switch data1 {
            case 1...3:
                return "Helix EXP \(data1)\(hw)"
            case 32:
                return "Helix Setlist \(Int(data2) + 1) (send PC after)"
            case 49...58:
                return "Helix Footswitch \(Int(data1) - 48)\(hw)"
            case 64:
                return "Helix Tap Tempo\(hw)"
            case 68:
                return (data2 == 0 ? "Helix Tuner Off" : "Helix Tuner On") + hw
            case 69:
                switch data2 {
                case 0...7:
                    return "Helix Snapshot \(Int(data2) + 1)"
                case 8:
                    return "Helix Next Snapshot"
                case 9:
                    return "Helix Prev Snapshot"
                default:
                    return "Helix Snapshot"
                }
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// Plain-English tooltip explaining the message for users new to MIDI.
    public var detailTooltip: String {
        let base: String
        switch statusType {
        case 0xB0:
            base = "Control Change #\(data1), value \(data2) on Channel \(channel)"
        case 0xC0:
            base = "Program Change #\(data1) on Channel \(channel)"
        case 0x90:
            if data2 == 0 {
                base = "Note Off \(Self.noteName(data1)) (#\(data1)) on Channel \(channel)"
            } else {
                base = "Note On \(Self.noteName(data1)) (#\(data1)), velocity \(data2) on Channel \(channel)"
            }
        case 0x80:
            base = "Note Off \(Self.noteName(data1)) (#\(data1)) on Channel \(channel)"
        case 0xE0:
            let bend = (Int(data2) << 7) | Int(data1)
            base = "Pitch Bend \(bend) on Channel \(channel)"
        case 0xD0:
            base = "Channel Pressure \(data1) on Channel \(channel)"
        case 0xA0:
            base = "Poly Pressure \(Self.noteName(data1)) (#\(data1)) = \(data2) on Channel \(channel)"
        default:
            base = shortDescription
        }
        if let hint = helixHint {
            return "\(base) — \(hint)"
        }
        return base
    }

    /// Converts a MIDI note number (0...127) to a standard note name (C-1...G9, 60 = C4).
    public static func noteName(_ note: UInt8) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let pitchClass = Int(note) % 12
        let octave = (Int(note) / 12) - 1
        return "\(names[pitchClass])\(octave)"
    }
}

/// Fixed-size value-type event captured on CoreMIDI threads with zero heap allocations.
public struct MIDIRawEvent: Equatable, Sendable {
    public let timestamp: CFAbsoluteTime
    public let origin: MIDISourceOrigin
    public let endpointRef: MIDIEndpointRef
    public let sourceUniqueID: MIDIUniqueID
    public let message: MIDIMessage
    public let delivery: MIDIDeliveryStatus

    static let empty = MIDIRawEvent(
        timestamp: 0,
        origin: .hardware,
        endpointRef: 0,
        sourceUniqueID: 0,
        message: MIDIMessage(status: 0, data1: 0, data2: 0, byteCount: 0),
        delivery: .muted
    )
}

/// Cumulative MIDI counters for diagnostics.
public struct MIDICounters: Equatable, Sendable {
    public var received: UInt64 = 0
    public var forwarded: UInt64 = 0
    public var droppedStopped: UInt64 = 0
    public var droppedMuted: UInt64 = 0
    public var droppedNoSink: UInt64 = 0
}

/// Pre-allocated, fixed-capacity MPSC ring buffer bridging concurrent CoreMIDI callbacks to the UI.
/// Performs zero heap allocations on `append(_:)`.
final class MIDIEventsRingBuffer: @unchecked Sendable {
    private let capacity: Int
    private let mask: UInt64
    private let lock = UnfairLock()
    private var storage: ContiguousArray<MIDIRawEvent>
    private var writeIndex: UInt64 = 0
    private var readIndex: UInt64 = 0
    private var counters = MIDICounters()

    init(capacity: Int = 64) {
        var cap = 2
        while cap < capacity { cap *= 2 }
        self.capacity = cap
        self.mask = UInt64(cap - 1)
        self.storage = ContiguousArray(repeating: .empty, count: cap)
    }

    /// Appends an event from any CoreMIDI or producer thread without allocating.
    func append(_ event: MIDIRawEvent) {
        lock.withLock {
            let slot = Int(writeIndex & mask)
            storage[slot] = event
            writeIndex &+= 1
            if writeIndex &- readIndex > UInt64(capacity) {
                readIndex = writeIndex &- UInt64(capacity)
            }
            counters.received &+= 1
            switch event.delivery {
            case .forwarded:
                counters.forwarded &+= 1
            case .engineStopped:
                counters.droppedStopped &+= 1
            case .muted:
                counters.droppedMuted &+= 1
            case .noPluginMIDI:
                counters.droppedNoSink &+= 1
            }
        }
    }

    /// Drains all unread events into `output` in chronological order.
    func drain(into output: inout [MIDIRawEvent]) {
        output.removeAll(keepingCapacity: true)
        lock.withLock {
            let available = writeIndex &- readIndex
            guard available > 0 else { return }
            let count = min(available, UInt64(capacity))
            let start = writeIndex &- count
            for offset in 0..<count {
                let slot = Int((start &+ offset) & mask)
                output.append(storage[slot])
            }
            readIndex = writeIndex
        }
    }

    /// Returns a consistent snapshot of cumulative event counters.
    func snapshotCounts() -> MIDICounters {
        lock.withLock { counters }
    }
}

/// Outcome of initializing the CoreMIDI client, input port, and virtual destination.
public struct MIDIHardwareStartResult: Equatable, Sendable {
    public let clientReady: Bool
    public let virtualPortReady: Bool
    public let errorStatus: OSStatus

    public init(clientReady: Bool, virtualPortReady: Bool, errorStatus: OSStatus = noErr) {
        self.clientReady = clientReady
        self.virtualPortReady = virtualPortReady
        self.errorStatus = errorStatus
    }
}

/// Abstraction over CoreMIDI for hermetic unit testing without touching `MIDIServer`.
public protocol MIDIHardwareProviding: AnyObject, Sendable {
    func start(
        virtualPortName: String,
        onSetupChanged: @escaping @Sendable () -> Void,
        onHardwareMessage: @escaping @Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void,
        onVirtualMessage: @escaping @Sendable (MIDIMessage) -> Void
    ) -> MIDIHardwareStartResult
    func listSources() -> [MIDISource]
    func connect(sources: [MIDISource])
    func stop()
}

/// No-op CoreMIDI backend used as the default in unit tests so tests never touch `MIDIServer`.
public final class NoOpMIDIHardware: MIDIHardwareProviding, @unchecked Sendable {
    public init() {}

    public func start(
        virtualPortName: String,
        onSetupChanged: @escaping @Sendable () -> Void,
        onHardwareMessage: @escaping @Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void,
        onVirtualMessage: @escaping @Sendable (MIDIMessage) -> Void
    ) -> MIDIHardwareStartResult {
        MIDIHardwareStartResult(clientReady: true, virtualPortReady: true, errorStatus: noErr)
    }

    public func listSources() -> [MIDISource] { [] }
    public func connect(sources: [MIDISource]) {}
    public func stop() {}
}

/// Production CoreMIDI backend using macOS 11+ MIDI 1.0 UMP APIs.
public final class SystemMIDIHardware: MIDIHardwareProviding, @unchecked Sendable {
    private let lock = UnfairLock()
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "MIDI")

    private var clientRef: MIDIClientRef = 0
    private var inputPortRef: MIDIPortRef = 0
    private var virtualDestRef: MIDIEndpointRef = 0
    private var connectedEndpoints: [MIDIEndpointRef: MIDIUniqueID] = [:]

    public init() {}

    deinit {
        stop()
    }

    public func start(
        virtualPortName: String,
        onSetupChanged: @escaping @Sendable () -> Void,
        onHardwareMessage: @escaping @Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void,
        onVirtualMessage: @escaping @Sendable (MIDIMessage) -> Void
    ) -> MIDIHardwareStartResult {
        stop()

        var client: MIDIClientRef = 0
        let clientStatus = MIDIClientCreateWithBlock("Pluck MIDI" as CFString, &client) { notificationPtr in
            let messageID = notificationPtr.pointee.messageID
            switch messageID {
            case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged:
                onSetupChanged()
            default:
                break
            }
        }

        guard clientStatus == noErr else {
            logger.error("Failed to create CoreMIDI client (\(clientStatus)).")
            return MIDIHardwareStartResult(clientReady: false, virtualPortReady: false, errorStatus: clientStatus)
        }

        var port: MIDIPortRef = 0
        let portStatus = MIDIInputPortCreateWithProtocol(
            client,
            "Pluck MIDI Input" as CFString,
            ._1_0,
            &port
        ) { eventListPtr, srcConnRefCon in
            let (endpointRef, uniqueID) = Self.unpackRefCon(srcConnRefCon)
            MIDIMessage.decodeUMPList(eventListPtr) { msg in
                onHardwareMessage(endpointRef, uniqueID, msg)
            }
        }

        guard portStatus == noErr else {
            logger.error("Failed to create CoreMIDI input port (\(portStatus)).")
            MIDIClientDispose(client)
            return MIDIHardwareStartResult(clientReady: false, virtualPortReady: false, errorStatus: portStatus)
        }

        var virtualDest: MIDIEndpointRef = 0
        let destStatus = MIDIDestinationCreateWithProtocol(
            client,
            virtualPortName as CFString,
            ._1_0,
            &virtualDest
        ) { eventListPtr, _ in
            MIDIMessage.decodeUMPList(eventListPtr) { msg in
                onVirtualMessage(msg)
            }
        }

        if destStatus != noErr {
            logger.warning("Failed to create virtual MIDI destination '\(virtualPortName, privacy: .public)' (\(destStatus)).")
            virtualDest = 0
        }

        lock.withLock {
            self.clientRef = client
            self.inputPortRef = port
            self.virtualDestRef = virtualDest
            self.connectedEndpoints = [:]
        }

        return MIDIHardwareStartResult(
            clientReady: true,
            virtualPortReady: destStatus == noErr,
            errorStatus: destStatus
        )
    }

    public func listSources() -> [MIDISource] {
        let count = MIDIGetNumberOfSources()
        guard count > 0 else { return [] }

        var result: [MIDISource] = []
        result.reserveCapacity(count)

        for index in 0..<count {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0 else { continue }

            // Skip offline/unplugged ghost endpoints persisted in Audio MIDI Setup.
            var offline: Int32 = 0
            if MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline) == noErr, offline != 0 {
                continue
            }

            var uniqueID: MIDIUniqueID = 0
            _ = MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

            let name = Self.endpointDisplayName(endpoint) ?? "MIDI Source \(index + 1)"
            result.append(MIDISource(endpointRef: endpoint, uniqueID: uniqueID, name: name))
        }

        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Connects exactly `sources`, touching only endpoints that changed so unrelated
    /// CoreMIDI setup notifications never interrupt MIDI from already-connected pedals.
    public func connect(sources: [MIDISource]) {
        lock.withLock {
            guard inputPortRef != 0 else { return }

            let desired = Dictionary(sources.map { ($0.endpointRef, $0) }, uniquingKeysWith: { first, _ in first })

            for (endpoint, uniqueID) in connectedEndpoints where desired[endpoint]?.uniqueID != uniqueID {
                _ = MIDIPortDisconnectSource(inputPortRef, endpoint)
                connectedEndpoints[endpoint] = nil
            }

            for source in desired.values where connectedEndpoints[source.endpointRef] == nil {
                let refCon = Self.packRefCon(endpointRef: source.endpointRef, uniqueID: source.uniqueID)
                let status = MIDIPortConnectSource(inputPortRef, source.endpointRef, refCon)
                if status == noErr {
                    connectedEndpoints[source.endpointRef] = source.uniqueID
                } else {
                    logger.warning("Failed to connect MIDI source '\(source.name, privacy: .public)' (\(status)).")
                }
            }
        }
    }

    public func stop() {
        let (client, port, dest, endpoints) = lock.withLock { () -> (MIDIClientRef, MIDIPortRef, MIDIEndpointRef, [MIDIEndpointRef]) in
            let current = (clientRef, inputPortRef, virtualDestRef, Array(connectedEndpoints.keys))
            clientRef = 0
            inputPortRef = 0
            virtualDestRef = 0
            connectedEndpoints = [:]
            return current
        }

        if port != 0 {
            for endpoint in endpoints {
                _ = MIDIPortDisconnectSource(port, endpoint)
            }
            MIDIPortDispose(port)
        }
        if dest != 0 {
            MIDIEndpointDispose(dest)
        }
        if client != 0 {
            MIDIClientDispose(client)
        }
    }

    // MARK: - Helpers

    private static func endpointDisplayName(_ endpoint: MIDIEndpointRef) -> String? {
        var displayName: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &displayName) == noErr,
           let cfStr = displayName?.takeRetainedValue() {
            let str = cfStr as String
            if !str.isEmpty { return str }
        }
        var name: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &name) == noErr,
           let cfStr = name?.takeRetainedValue() {
            let str = cfStr as String
            if !str.isEmpty { return str }
        }
        return nil
    }

    /// Packs `(endpointRef, uniqueID)` into an opaque 64-bit value (never dereferenced).
    static func packRefCon(endpointRef: MIDIEndpointRef, uniqueID: MIDIUniqueID) -> UnsafeMutableRawPointer? {
        let packed = (UInt64(endpointRef) << 32) | UInt64(UInt32(bitPattern: uniqueID))
        return UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: packed))
    }

    /// Unpacks `(endpointRef, uniqueID)` from an opaque `srcConnRefCon`.
    static func unpackRefCon(_ refCon: UnsafeMutableRawPointer?) -> (MIDIEndpointRef, MIDIUniqueID) {
        guard let refCon else { return (0, 0) }
        let packed = UInt64(UInt(bitPattern: refCon))
        let endpointRef = MIDIEndpointRef((packed >> 32) & 0xFFFF_FFFF)
        let uniqueID = MIDIUniqueID(bitPattern: UInt32(packed & 0xFFFF_FFFF))
        return (endpointRef, uniqueID)
    }
}
