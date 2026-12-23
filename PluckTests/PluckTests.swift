import XCTest
import AVFoundation
import AudioToolbox
import CoreAudio
import CoreAudioKit
import CoreMIDI
import SwiftUI
@testable import Pluck

// MARK: - Test Mocks

private final class MockAudioHardware: AudioHardwareProviding, @unchecked Sendable {
    private let lock = NSLock()
    var devices: [AudioDevice]
    var defaultInputID: AudioDeviceID?
    var defaultOutputID: AudioDeviceID?
    var bufferSizes: [AudioDeviceID: UInt32] = [:]
    /// The smallest buffer size the hardware accepts; smaller requests are clamped up to it.
    var minimumBufferSize: UInt32 = 0
    var sampleRates: [AudioDeviceID: Double] = [:]
    var destroyedOrphansCount = 0
    var createdAggregateID: AudioDeviceID = 9000
    var listenerQueue: DispatchQueue?
    var listenerBlock: (@Sendable () -> Void)?
    /// When set, holds the audio queue at the start of passive activation until signalled.
    var activationGate: DispatchSemaphore?

    init(devices: [AudioDevice], defaultInputID: AudioDeviceID? = nil, defaultOutputID: AudioDeviceID? = nil) {
        self.devices = devices
        self.defaultInputID = defaultInputID
        self.defaultOutputID = defaultOutputID
    }

    func destroyAllOrphanedAggregateDevices() {
        lock.lock()
        destroyedOrphansCount += 1
        let gate = activationGate
        lock.unlock()
        gate?.wait()
    }

    func getAllDevices() -> [AudioDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    func getDefaultDeviceID(isInput: Bool) -> AudioDeviceID? {
        lock.lock()
        defer { lock.unlock() }
        return isInput ? defaultInputID : defaultOutputID
    }

    func getBufferSize(deviceID: AudioDeviceID) -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        return bufferSizes[deviceID] ?? 128
    }

    func setBufferSize(deviceID: AudioDeviceID, size: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        bufferSizes[deviceID] = max(size, minimumBufferSize)
        return true
    }

    func getNominalSampleRate(deviceID: AudioDeviceID) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return sampleRates[deviceID] ?? 48000.0
    }

    func setNominalSampleRate(deviceID: AudioDeviceID, sampleRate: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        sampleRates[deviceID] = sampleRate
        return true
    }

    func getChannelCount(deviceID: AudioDeviceID, isInput: Bool) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let dev = devices.first(where: { $0.deviceID == deviceID }) else { return 0 }
        return isInput ? dev.inputChannels : dev.outputChannels
    }

    func getSubDeviceUIDs(for multiOutputDeviceID: AudioDeviceID) -> [String] { [] }

    func getDeviceID(for uid: String) -> AudioDeviceID? {
        lock.lock()
        defer { lock.unlock() }
        return devices.first(where: { $0.uid == uid })?.deviceID
    }

    func createMultiOutputAggregate(for multiOutputDeviceID: AudioDeviceID) -> AudioDeviceID? {
        createdAggregateID
    }

    @discardableResult
    func destroyAggregateDevice(_ deviceID: AudioDeviceID) -> Bool { true }

    func getDeviceLatencyFrames(deviceID: AudioDeviceID, isInput: Bool) -> UInt32 { 64 }

    func addDevicesListener(queue: DispatchQueue, block: @escaping @Sendable () -> Void) -> DeviceListenerToken? {
        lock.lock()
        self.listenerQueue = queue
        self.listenerBlock = block
        lock.unlock()
        return nil
    }

    func simulateDeviceListChange(_ newDevices: [AudioDevice]) {
        lock.lock()
        self.devices = newDevices
        let queue = self.listenerQueue
        let block = self.listenerBlock
        lock.unlock()
        if let queue, let block {
            queue.async(execute: block)
        }
    }
}

private final class MockAudioBackend: AudioBackendControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _activeEngineID: ObjectIdentifier? = nil
    private var _availableSubTypes: Set<OSType> = []
    private var _configureCount = 0
    private var _lastConfiguredBufferSize: UInt32?
    private var _stopCount = 0
    private var _isRunning = false
    private var _engineStoppedItself = false
    private var _shouldThrowOnStart = false
    private var _isConfiguring = false
    private var _configureGate: DispatchSemaphore? = nil

    var activeEngineID: ObjectIdentifier? {
        get { lock.withLock { _activeEngineID } }
        set { lock.withLock { _activeEngineID = newValue } }
    }

    var availableSubTypes: Set<OSType> {
        get { lock.withLock { _availableSubTypes } }
        set { lock.withLock { _availableSubTypes = newValue } }
    }

    var componentAvailable: Bool {
        get { lock.withLock { !_availableSubTypes.isEmpty } }
        set {
            lock.withLock {
                _availableSubTypes = newValue
                    ? Set(SupportedPlugin.allCases.map { $0.componentDescription.componentSubType })
                    : []
            }
        }
    }

    var configureCount: Int {
        lock.withLock { _configureCount }
    }

    var lastConfiguredBufferSize: UInt32? {
        lock.withLock { _lastConfiguredBufferSize }
    }

    var stopCount: Int {
        lock.withLock { _stopCount }
    }

    var isRunning: Bool {
        lock.withLock { _isRunning }
    }

    var isEngineRunning: Bool {
        lock.withLock { _isRunning && !_engineStoppedItself }
    }

    /// Stands in for `AVAudioEngine` stopping itself when its hardware configuration changes.
    func simulateEngineStoppingItself() {
        lock.withLock { _engineStoppedItself = true }
    }

    var shouldThrowOnStart: Bool {
        get { lock.withLock { _shouldThrowOnStart } }
        set { lock.withLock { _shouldThrowOnStart = newValue } }
    }

    var isConfiguring: Bool {
        lock.withLock { _isConfiguring }
    }

    var configureGate: DispatchSemaphore? {
        get { lock.withLock { _configureGate } }
        set { lock.withLock { _configureGate = newValue } }
    }

    /// When true, instantiation succeeds with a stand-in Apple effect instead of failing.
    var returnsStandInUnit: Bool {
        get { lock.withLock { _returnsStandInUnit } }
        set { lock.withLock { _returnsStandInUnit = newValue } }
    }
    private var _returnsStandInUnit = false

    /// Optional MIDI schedule block returned by `midiScheduleBlock(for:)` in tests.
    var customMIDIScheduleBlock: AUScheduleMIDIEventBlock? {
        get { lock.withLock { _customMIDIScheduleBlock } }
        set { lock.withLock { _customMIDIScheduleBlock = newValue } }
    }
    private var _customMIDIScheduleBlock: AUScheduleMIDIEventBlock? = nil

    func midiScheduleBlock(for audioUnit: AVAudioUnit?) -> AUScheduleMIDIEventBlock? {
        lock.withLock { _customMIDIScheduleBlock }
    }

    /// Component subtypes the backend was asked to instantiate, in order.
    var instantiatedSubTypes: [OSType] {
        lock.withLock { _instantiatedSubTypes }
    }
    private var _instantiatedSubTypes: [OSType] = []

    /// When true, instantiation completions are held until `completeNextInstantiation()`.
    var defersInstantiation: Bool {
        get { lock.withLock { _defersInstantiation } }
        set { lock.withLock { _defersInstantiation = newValue } }
    }
    private var _defersInstantiation = false
    private var _deferredCompletions: [@Sendable (AVAudioUnit?, Error?) -> Void] = []

    var deferredInstantiationCount: Int {
        lock.withLock { _deferredCompletions.count }
    }

    func completeNextInstantiation() {
        let completion: (@Sendable (AVAudioUnit?, Error?) -> Void)? = lock.withLock {
            _deferredCompletions.isEmpty ? nil : _deferredCompletions.removeFirst()
        }
        completion?(AVAudioUnitDelay(), nil)
    }

    func isComponentAvailable(_ desc: AudioComponentDescription) -> Bool {
        lock.withLock { _availableSubTypes.contains(desc.componentSubType) }
    }

    func instantiateAudioUnit(_ desc: AudioComponentDescription, completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void) {
        let deferred: Bool = lock.withLock {
            _instantiatedSubTypes.append(desc.componentSubType)
            if _defersInstantiation {
                _deferredCompletions.append(completion)
            }
            return _defersInstantiation
        }
        if deferred { return }
        if returnsStandInUnit {
            completion(AVAudioUnitDelay(), nil)
            return
        }
        completion(nil, NSError(domain: "MockAudioBackend", code: -1, userInfo: [NSLocalizedDescriptionKey: "Mock AU unavailable"]))
    }

    func preparePassively(audioUnit: AVAudioUnit, ringBuffer: AudioRingBuffer) {}

    func configureAndStart(
        audioUnit: AVAudioUnit?,
        inputDeviceID: AudioDeviceID,
        inputChannel: Int,
        captureSampleRate: Float64,
        targetOutputDeviceID: AudioDeviceID,
        targetSampleRate: Float64,
        totalOutputChannels: Int,
        subDeviceChannelCounts: [Int]?,
        bufferSize: UInt32,
        ringBuffer: AudioRingBuffer,
        shouldStart: Bool
    ) throws {
        let gate: DispatchSemaphore? = lock.withLock {
            _isConfiguring = true
            return _configureGate
        }
        gate?.wait()
        try lock.withLock {
            _isConfiguring = false
            _configureCount += 1
            _lastConfiguredBufferSize = bufferSize
            if _shouldThrowOnStart {
                throw NSError(domain: "MockAudioBackend", code: -2, userInfo: [NSLocalizedDescriptionKey: "Simulated start error"])
            }
            _isRunning = shouldStart
            _engineStoppedItself = false
        }
    }

    func stopAll() {
        lock.withLock {
            _stopCount += 1
            _isRunning = false
        }
    }
}

private final class MockUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock { values[defaultName] = value }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) {
        _value = value
    }

    var value: Value {
        lock.withLock { _value }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&_value) }
    }
}

private struct MockMicrophonePermission: MicrophonePermissionProviding {
    func authorizationStatus() -> AVAuthorizationStatus { .authorized }

    func requestAccess(completion: @escaping @Sendable (Bool) -> Void) { completion(true) }
}

private struct MockDeniedMicrophonePermission: MicrophonePermissionProviding {
    func authorizationStatus() -> AVAuthorizationStatus { .denied }

    func requestAccess(completion: @escaping @Sendable (Bool) -> Void) { completion(false) }
}

private final class MockMIDIHardware: MIDIHardwareProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _sources: [MIDISource]
    private var _connectedSources: [MIDISource] = []
    private var _startCount = 0
    private var _stopCount = 0
    private var _onSetupChanged: (@Sendable () -> Void)?
    private var _onHardwareMessage: (@Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void)?
    private var _onVirtualMessage: (@Sendable (MIDIMessage) -> Void)?

    var startResult = MIDIHardwareStartResult(clientReady: true, virtualPortReady: true, errorStatus: noErr)

    init(sources: [MIDISource] = []) {
        self._sources = sources
    }

    var sources: [MIDISource] {
        get { lock.withLock { _sources } }
        set { lock.withLock { _sources = newValue } }
    }

    var connectedSources: [MIDISource] {
        lock.withLock { _connectedSources }
    }

    var startCount: Int { lock.withLock { _startCount } }
    var stopCount: Int { lock.withLock { _stopCount } }

    func start(
        virtualPortName: String,
        onSetupChanged: @escaping @Sendable () -> Void,
        onHardwareMessage: @escaping @Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void,
        onVirtualMessage: @escaping @Sendable (MIDIMessage) -> Void
    ) -> MIDIHardwareStartResult {
        lock.withLock {
            _startCount += 1
            _onSetupChanged = onSetupChanged
            _onHardwareMessage = onHardwareMessage
            _onVirtualMessage = onVirtualMessage
            return startResult
        }
    }

    func listSources() -> [MIDISource] {
        lock.withLock { _sources }
    }

    func connect(sources: [MIDISource]) {
        lock.withLock {
            _connectedSources = sources
        }
    }

    func stop() {
        lock.withLock {
            _stopCount += 1
            _connectedSources = []
            _onSetupChanged = nil
            _onHardwareMessage = nil
            _onVirtualMessage = nil
        }
    }

    func simulateSetupChanged(newSources: [MIDISource]) {
        let cb: (@Sendable () -> Void)? = lock.withLock {
            _sources = newSources
            return _onSetupChanged
        }
        cb?()
    }

    func simulateHardwareMessage(from source: MIDISource, message: MIDIMessage) {
        let cb: (@Sendable (MIDIEndpointRef, MIDIUniqueID, MIDIMessage) -> Void)? = lock.withLock {
            _onHardwareMessage
        }
        cb?(source.endpointRef, source.uniqueID, message)
    }

    func simulateVirtualMessage(_ message: MIDIMessage) {
        let cb: (@Sendable (MIDIMessage) -> Void)? = lock.withLock {
            _onVirtualMessage
        }
        cb?(message)
    }
}

// MARK: - Test Suite

/// Window that takes any frame it is given, with a live-resize state and autosave name the test controls.
private final class DeferredEditorAudioUnit: AUAudioUnit, @unchecked Sendable {
    typealias EditorRequest = (NSViewController?) -> Void

    private static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x706b4445,
        componentManufacturer: 0x706b5473,
        componentFlags: 0,
        componentFlagsMask: 0
    )
    private static let lock = NSLock()
    nonisolated(unsafe) private static var isRegistered = false
    nonisolated(unsafe) private static var editorRequests: [EditorRequest] = []

    private var inputBusArray: AUAudioUnitBusArray?
    private var outputBusArray: AUAudioUnitBusArray?

    static var pendingEditorRequestCount: Int {
        lock.withLock { editorRequests.count }
    }

    static func instantiate() async throws -> AVAudioUnit {
        lock.withLock {
            if !isRegistered {
                AUAudioUnit.registerSubclass(DeferredEditorAudioUnit.self, as: componentDescription, name: "PluckTests: Deferred Editor", version: 1)
                isRegistered = true
            }
            editorRequests.removeAll()
        }
        return try await AVAudioUnit.instantiate(with: componentDescription, options: [])
    }

    static func answerEditorRequest(with viewController: NSViewController?) {
        let request: EditorRequest? = lock.withLock { editorRequests.isEmpty ? nil : editorRequests.removeFirst() }
        request?(viewController)
    }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else { return }
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: format)])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
    }

    override var inputBusses: AUAudioUnitBusArray {
        inputBusArray ?? AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [])
    }

    override var outputBusses: AUAudioUnitBusArray {
        outputBusArray ?? AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [])
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        { _, _, _, _, _, _, _ in noErr }
    }

    override func requestViewController(completionHandler: @escaping EditorRequest) {
        Self.lock.withLock { Self.editorRequests.append(completionHandler) }
    }
}

@MainActor
private final class EditorHostModel: ObservableObject {
    @Published var showsEditor = true
}

private struct EditorHostView: View {
    @ObservedObject var model: EditorHostModel
    let audioUnit: AVAudioUnit
    let fitPolicy: EditorWindowFitPolicy

    var body: some View {
        if model.showsEditor {
            AUViewRepresentable(audioUnit: audioUnit, minimumEditorSize: CGSize(width: 954, height: 425), sidebarWidth: 291, fitPolicy: fitPolicy)
        }
    }
}

private final class TestEditorWindow: NSWindow {
    var simulatesLiveResize = false
    var simulatedAutosaveName = ""

    override var inLiveResize: Bool { simulatesLiveResize }
    override var frameAutosaveName: NSWindow.FrameAutosaveName { simulatedAutosaveName }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    static func make(contentSize: NSSize) -> TestEditorWindow {
        let window = TestEditorWindow(
            contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: contentSize),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }
}

/// An editor scroll view in an off-screen window, with the growth timer and the screen under the test's control.
@MainActor
private final class EditorGrowthRig {
    let window: TestEditorWindow
    let scrollView = AUPluginScrollView(frame: .zero)
    var screen: NSRect?
    private(set) var scheduledCount = 0
    private var scheduled: [@Sendable () -> Void] = []

    init(contentSize: NSSize, attached: Bool = true) {
        window = TestEditorWindow.make(contentSize: contentSize)
        screen = NSRect(x: 0, y: 0, width: 4000, height: 3000)
        scrollView.frame = NSRect(origin: .zero, size: contentSize)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = NSView()
        scrollView.scheduleAfter = { [unowned self] _, work in
            self.scheduledCount += 1
            self.scheduled.append(work)
        }
        scrollView.screenVisibleFrame = { [unowned self] _ in self.screen }
        if attached {
            attach()
        }
    }

    func attach() {
        window.contentView?.addSubview(scrollView)
    }

    /// Stands in for the 0.3 s growth delay elapsing.
    func fireScheduled() {
        let due = scheduled
        scheduled = []
        due.forEach { $0() }
    }
}

final class PluckTests: XCTestCase {

    private func makeIsolatedDefaults() -> UserDefaults {
        MockUserDefaults()
    }

    private func makeStateDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PluckTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeSuiteDefaults() throws -> UserDefaults {
        // A suite named by a path keeps its file in the temporary directory instead of ~/Library/Preferences
        let suitePath = makeStateDirectory().appendingPathComponent("preferences").path
        return try XCTUnwrap(UserDefaults(suiteName: suitePath))
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 5.0,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for condition.", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - Ring Buffer Tests

    func testAudioRingBufferWriteAndRead() {
        let ringBuffer = AudioRingBuffer(capacity: 1024)
        let count = 256
        let inputSamples: [Float] = (0..<count).map { Float($0) * 0.1 }

        let written = inputSamples.withUnsafeBufferPointer { ptr in
            ringBuffer.write(from: ptr.baseAddress!, count: count)
        }
        XCTAssertEqual(written, count)
        XCTAssertEqual(ringBuffer.availableToRead(), count)

        var outputSamples = [Float](repeating: 0.0, count: count)
        let readCount = outputSamples.withUnsafeMutableBufferPointer { ptr in
            ringBuffer.read(into: ptr.baseAddress!, count: count)
        }

        XCTAssertEqual(readCount, count)
        XCTAssertEqual(ringBuffer.availableToRead(), 0)
        for i in 0..<count {
            XCTAssertEqual(outputSamples[i], inputSamples[i], accuracy: 0.0001)
        }
    }

    func testAudioRingBufferReadZeroPaddingOnUnderrun() {
        let ringBuffer = AudioRingBuffer(capacity: 512)
        let inputSamples: [Float] = [1.0, 2.0, 3.0, 4.0]

        inputSamples.withUnsafeBufferPointer { ptr in
            _ = ringBuffer.write(from: ptr.baseAddress!, count: inputSamples.count)
        }

        let readCount = 8
        var outputSamples = [Float](repeating: -99.0, count: readCount)
        let actuallyRead = outputSamples.withUnsafeMutableBufferPointer { ptr in
            ringBuffer.read(into: ptr.baseAddress!, count: readCount)
        }

        XCTAssertEqual(actuallyRead, 4)
        XCTAssertEqual(outputSamples, [1.0, 2.0, 3.0, 4.0, 0.0, 0.0, 0.0, 0.0])
    }

    func testAudioRingBufferWraparound() {
        let ringBuffer = AudioRingBuffer(capacity: 64)
        let firstBatch: [Float] = (0..<40).map { Float($0) }
        firstBatch.withUnsafeBufferPointer { ptr in
            _ = ringBuffer.write(from: ptr.baseAddress!, count: 40)
        }

        var readBuf = [Float](repeating: 0.0, count: 40)
        readBuf.withUnsafeMutableBufferPointer { ptr in
            _ = ringBuffer.read(into: ptr.baseAddress!, count: 40)
        }

        let secondBatch: [Float] = (100..<140).map { Float($0) }
        secondBatch.withUnsafeBufferPointer { ptr in
            let written = ringBuffer.write(from: ptr.baseAddress!, count: 40)
            XCTAssertEqual(written, 40)
        }

        var secondRead = [Float](repeating: 0.0, count: 40)
        secondRead.withUnsafeMutableBufferPointer { ptr in
            _ = ringBuffer.read(into: ptr.baseAddress!, count: 40)
        }

        for i in 0..<40 {
            XCTAssertEqual(secondRead[i], secondBatch[i])
        }
    }

    func testAudioRingBufferOverflowProtection() {
        let ringBuffer = AudioRingBuffer(capacity: 64)
        let fillBatch = [Float](repeating: 1.0, count: 64)
        fillBatch.withUnsafeBufferPointer { ptr in
            XCTAssertEqual(ringBuffer.write(from: ptr.baseAddress!, count: 64), 64)
        }

        let overflowBatch = [Float](repeating: 99.0, count: 10)
        let overflowWritten = overflowBatch.withUnsafeBufferPointer { ptr in
            ringBuffer.write(from: ptr.baseAddress!, count: 10)
        }
        XCTAssertEqual(overflowWritten, 0)

        var readBuf = [Float](repeating: 0.0, count: 64)
        readBuf.withUnsafeMutableBufferPointer { ptr in
            _ = ringBuffer.read(into: ptr.baseAddress!, count: 64)
        }
        XCTAssertTrue(readBuf.allSatisfy { $0 == 1.0 })
    }

    func testAudioRingBufferDriftProtectionWithCrossfade() {
        let ringBuffer = AudioRingBuffer(capacity: 4096)
        let bigBatch: [Float] = (0..<2500).map { Float($0) }
        bigBatch.withUnsafeBufferPointer { ptr in
            _ = ringBuffer.write(from: ptr.baseAddress!, count: 2500)
        }

        var readBuf = [Float](repeating: 0.0, count: 128)
        readBuf.withUnsafeMutableBufferPointer { ptr in
            _ = ringBuffer.read(into: ptr.baseAddress!, count: 128, bufferSize: 128)
        }

        let remaining = ringBuffer.availableToRead()
        XCTAssertLessThanOrEqual(remaining, 512)
        // Post-crossfade samples (index 64..<128) must come from the recent window (around 1988 + i)
        XCTAssertEqual(readBuf[64], Float(2500 - 512 + 64), accuracy: 0.01)
    }

    func testAudioRingBufferConcurrentStressLossless() {
        let ringBuffer = AudioRingBuffer(capacity: 4096)
        ringBuffer.driftProtectionEnabled = false
        let totalSamples = 50_000
        let group = DispatchGroup()

        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            var written = 0
            let temp = UnsafeMutablePointer<Float>.allocate(capacity: 128)
            defer { temp.deallocate() }

            while written < totalSamples {
                let chunkSize = min(128, totalSamples - written)
                for i in 0..<chunkSize {
                    temp[i] = Float(written + i + 1)
                }
                let n = ringBuffer.write(from: temp, count: chunkSize)
                written += n
                if n == 0 { usleep(50) }
            }
        }

        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            var readCount = 0
            var expectedNext: Float = 1.0
            let temp = UnsafeMutablePointer<Float>.allocate(capacity: 128)
            defer { temp.deallocate() }

            while readCount < totalSamples {
                let avail = ringBuffer.availableToRead()
                if avail > 0 {
                    let toRead = min(avail, 128)
                    let actuallyRead = ringBuffer.read(into: temp, count: toRead)
                    XCTAssertEqual(actuallyRead, toRead)
                    for i in 0..<actuallyRead {
                        XCTAssertEqual(temp[i], expectedNext, "Out-of-order or corrupted sample at \(readCount + i)")
                        expectedNext += 1.0
                    }
                    readCount += actuallyRead
                } else {
                    usleep(50)
                }
            }
        }

        let result = group.wait(timeout: .now() + 5.0)
        XCTAssertEqual(result, .success, "Concurrent lossless stress test timed out or deadlocked.")
    }

    // MARK: - Output Channel Mapping Tests

    func testOutputChannelMapping() {
        XCTAssertEqual(CoreAudioHelper.createOutputChannelMap(totalChannels: 2), [0, 1])
        XCTAssertEqual(CoreAudioHelper.createOutputChannelMap(totalChannels: 1), [0])
        XCTAssertEqual(CoreAudioHelper.createOutputChannelMap(totalChannels: 4), [0, 1, -1, -1])
        XCTAssertEqual(CoreAudioHelper.createOutputChannelMap(totalChannels: 0), [])

        // Multi-Output: 18-ch interface + 2-ch headphones -> only 1-2 of each subdevice receive audio
        let expected20 = [0, 1] + [Int32](repeating: -1, count: 16) + [0, 1]
        XCTAssertEqual(
            CoreAudioHelper.createOutputChannelMap(totalChannels: 20, subDeviceChannelCounts: [18, 2]),
            expected20
        )

        // Multi-Output with mono first subdevice
        XCTAssertEqual(
            CoreAudioHelper.createOutputChannelMap(totalChannels: 3, subDeviceChannelCounts: [1, 2]),
            [0, 0, 1]
        )

        // Single-channel Multi-Output
        XCTAssertEqual(
            CoreAudioHelper.createOutputChannelMap(totalChannels: 1, subDeviceChannelCounts: [1]),
            [0]
        )
    }

    // MARK: - Hermetic Manager & State Machine Tests

    @MainActor
    func testAudioEngineManagerInitializationAndStop() {
        let guitarIn = AudioDevice(deviceID: 10, name: "Scarlett", uid: "scarlett-uid", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let speakersOut = AudioDevice(deviceID: 20, name: "Headphones", uid: "hp-uid", inputChannels: 0, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [guitarIn, speakersOut], defaultInputID: 10, defaultOutputID: 20)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults, stateDirectoryURL: makeStateDirectory())
        XCTAssertFalse(manager.isRunning)
        XCTAssertFalse(manager.isBypassed)
        XCTAssertEqual(hardware.destroyedOrphansCount, 0, "init() must be side-effect free.")

        manager.stopEngine()
        XCTAssertFalse(manager.isRunning)
    }

    @MainActor
    func testBypassTogglePersistsAndUpdatesState() {
        let defaults = makeIsolatedDefaults()
        let hardware = MockAudioHardware(devices: [])
        let backend = MockAudioBackend()
        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults, stateDirectoryURL: makeStateDirectory())

        XCTAssertFalse(manager.isBypassed)
        manager.toggleBypass()
        XCTAssertTrue(manager.isBypassed)
        XCTAssertTrue(defaults.bool(forKey: "pluck.isBypassed"))
    }

    @MainActor
    func testDoubleReconfigurationClampRegression() {
        let twoCh = AudioDevice(deviceID: 10, name: "2Ch Interface", uid: "2ch-uid", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let oneCh = AudioDevice(deviceID: 11, name: "1Ch Interface", uid: "1ch-uid", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [twoCh, oneCh], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults, stateDirectoryURL: makeStateDirectory())
        manager.selectedInputChannel = 1 // Channel 2
        XCTAssertEqual(manager.selectedInputChannel, 1)

        // Switching to a 1-channel device must clamp inputChannel to 0 without firing nested didSet storms
        manager.selectedInputDevice = oneCh
        XCTAssertEqual(manager.selectedInputChannel, 0)
    }

    @MainActor
    private func makeBufferRig(minimumBufferSize: UInt32 = 0) async -> (manager: AudioEngineManager, hardware: MockAudioHardware, backend: MockAudioBackend) {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [interface], defaultInputID: 10, defaultOutputID: 10)
        hardware.minimumBufferSize = minimumBufferSize
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.activeUnit != nil }
        return (manager, hardware, backend)
    }

    /// Round-trip estimate at 48 kHz: device latencies, input and output buffers, and the ring buffer's cushion.
    private func expectedLatencyMs(hardware: MockAudioHardware, bufferSize: UInt32, ringFrames: UInt32) -> Double {
        let deviceLatency = hardware.getDeviceLatencyFrames(deviceID: 10, isInput: true) + hardware.getDeviceLatencyFrames(deviceID: 10, isInput: false)
        return Double(deviceLatency + bufferSize * 2 + ringFrames) / 48000.0 * 1000.0
    }

    @MainActor
    func testStartUsesTheBufferSizeTheHardwareAccepted() async throws {
        let rig = await makeBufferRig(minimumBufferSize: 512)
        rig.manager.selectedBufferSize = 32
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }

        // The hardware clamped 32 up to 512, and the backend prepares its ring buffer from that
        XCTAssertEqual(rig.backend.lastConfiguredBufferSize, 512)
        XCTAssertEqual(rig.manager.selectedBufferSize, 512)
        let latency = try XCTUnwrap(rig.manager.estimatedRoundTripLatencyMs)
        XCTAssertEqual(latency, expectedLatencyMs(hardware: rig.hardware, bufferSize: 512, ringFrames: 1024), accuracy: 0.001)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testLatencyReadoutFollowsABufferSizeChangeWhileRunning() async throws {
        let rig = await makeBufferRig()
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        let atStart = try XCTUnwrap(rig.manager.estimatedRoundTripLatencyMs)
        XCTAssertEqual(atStart, expectedLatencyMs(hardware: rig.hardware, bufferSize: 128, ringFrames: 512), accuracy: 0.001)

        // Both hardware buffers grow; the ring buffer keeps the cushion it was started with
        rig.manager.selectedBufferSize = 512
        await waitUntil { rig.manager.estimatedRoundTripLatencyMs != atStart }
        let at512 = try XCTUnwrap(rig.manager.estimatedRoundTripLatencyMs)
        XCTAssertEqual(at512, expectedLatencyMs(hardware: rig.hardware, bufferSize: 512, ringFrames: 512), accuracy: 0.001)

        // The hardware accepts 256 when 64 is requested, and the readout uses what it accepted
        rig.hardware.minimumBufferSize = 256
        rig.manager.selectedBufferSize = 64
        await waitUntil { rig.manager.selectedBufferSize == 256 && rig.manager.estimatedRoundTripLatencyMs != at512 }
        let at256 = try XCTUnwrap(rig.manager.estimatedRoundTripLatencyMs)
        XCTAssertEqual(at256, expectedLatencyMs(hardware: rig.hardware, bufferSize: 256, ringFrames: 512), accuracy: 0.001)

        // Stopped: a buffer change publishes no latency
        rig.manager.stopEngine()
        rig.manager.selectedBufferSize = 512
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(rig.manager.estimatedRoundTripLatencyMs)
    }

    func testRingBufferStartPreparationSetsTargetAndCushionFromOneSize() {
        let ring = AudioRingBuffer()
        ring.prepareForStart(bufferSize: 512)
        XCTAssertEqual(ring.targetBufferSize(), 512)
        XCTAssertEqual(ring.availableToRead(), 1024)

        ring.prepareForStart(bufferSize: 32)
        XCTAssertEqual(ring.targetBufferSize(), 32)
        XCTAssertEqual(ring.availableToRead(), 512)
    }

    @MainActor
    func testStopDuringStartRaceRegression() async {
        let dev = AudioDevice(deviceID: 10, name: "Interface", uid: "if-uid", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [dev], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        let configureGate = DispatchSemaphore(value: 0)
        backend.configureGate = configureGate
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: defaults, stateDirectoryURL: makeStateDirectory())
        var startCallbacks = 0
        manager.engineStartCallbackObserver = { startCallbacks += 1 }

        // Simulate start -> immediate panic stop
        manager.startEngine()
        await waitUntil { backend.isConfiguring }
        manager.stopEngine()
        configureGate.signal()
        await waitUntil { startCallbacks == 1 && !backend.isRunning }

        XCTAssertEqual(backend.configureCount, 1)
        XCTAssertFalse(manager.isRunning)
        XCTAssertFalse(backend.isRunning)
    }

    @MainActor
    func testFailedStartDoesNotGoLiveOnALaterRoutingOrBufferChange() async throws {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [interface, builtInMic], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.activeUnit != nil }

        backend.shouldThrowOnStart = true
        manager.startEngine()
        await waitUntil { manager.engineState.isError }
        XCTAssertEqual(backend.configureCount, 1)
        let bufferSizesAfterFailure = hardware.bufferSizes

        // The backend would start now, but nobody pressed Start again
        backend.shouldThrowOnStart = false
        manager.selectedInputChannel = 1
        try await Task.sleep(nanoseconds: 300_000_000)
        manager.selectedInputDevice = builtInMic
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(backend.configureCount, 1)
        XCTAssertFalse(backend.isRunning)
        XCTAssertFalse(manager.isRunning)

        manager.selectedBufferSize = 512
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(hardware.bufferSizes, bufferSizesAfterFailure)

        // Pressing Start is still what starts the engine
        manager.startEngine()
        await waitUntil { manager.isRunning }
        XCTAssertEqual(backend.configureCount, 2)
        manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testStartThatCannotLoadThePluginDoesNotGoLiveOnALaterRoutingChange() async throws {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [interface], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.engineState.isError }

        // Start retries the load, which fails again
        manager.startEngine()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(manager.activeUnit)

        // The plugin would load now, but nobody pressed Start again
        backend.returnsStandInUnit = true
        manager.selectedInputChannel = 1
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(backend.configureCount, 0)
        XCTAssertFalse(backend.isRunning)
        XCTAssertFalse(manager.isRunning)
    }

    @MainActor
    func testStartWithoutDevicesDoesNotGoLiveWhenDevicesAreSelectedLater() async throws {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [])
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.activeUnit != nil }

        manager.startEngine()
        await waitUntil { manager.engineState.isError }
        XCTAssertEqual(manager.statusMessage, "Input or output device not selected.")

        manager.selectedInputDevice = interface
        manager.selectedOutputDevice = interface
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(backend.configureCount, 0)
        XCTAssertFalse(backend.isRunning)
        XCTAssertFalse(manager.isRunning)
    }

    @MainActor
    func testRoutingChangeDuringAStartThatThenFailsEndsInAnErrorWithoutStartingAudio() async throws {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [interface], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.activeUnit != nil }

        // Hold the start inside the backend, where it is going to fail
        let gate = DispatchSemaphore(value: 0)
        backend.configureGate = gate
        backend.shouldThrowOnStart = true
        manager.startEngine()
        await waitUntil { backend.isConfiguring }

        // The routing change is queued behind the start
        manager.selectedInputChannel = 1
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(manager.engineState, .starting)
        backend.configureGate = nil
        gate.signal()

        await waitUntil { manager.engineState.isError }
        XCTAssertFalse(manager.isBusy)
        XCTAssertEqual(manager.statusMessage, "Start failed: Simulated start error")

        // The queued change must not have tried again
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(backend.configureCount, 1)
        XCTAssertFalse(backend.isRunning)
        XCTAssertTrue(manager.engineState.isError)

        // Pressing Start is still what starts the engine
        backend.shouldThrowOnStart = false
        manager.startEngine()
        await waitUntil { manager.isRunning }
        XCTAssertEqual(backend.configureCount, 2)
        manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testRoutingChangeAfterAFailedStartDoesNotReplaceANewerError() async throws {
        final class RevocablePermission: MicrophonePermissionProviding, @unchecked Sendable {
            private let lock = NSLock()
            private var denied = false
            func revoke() { lock.withLock { denied = true } }
            func authorizationStatus() -> AVAuthorizationStatus { lock.withLock { denied ? .denied : .authorized } }
            func requestAccess(completion: @escaping @Sendable (Bool) -> Void) { completion(authorizationStatus() == .authorized) }
        }
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [interface], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let permission = RevocablePermission()
        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: permission, userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.activeUnit != nil }

        backend.shouldThrowOnStart = true
        manager.startEngine()
        await waitUntil { manager.engineState.isError }

        // The next attempt is refused before it reaches the audio queue
        permission.revoke()
        manager.startEngine()
        XCTAssertEqual(manager.statusMessage, "Microphone access denied in System Settings.")

        manager.selectedInputChannel = 1
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(manager.statusMessage, "Microphone access denied in System Settings.")
        XCTAssertEqual(backend.configureCount, 1)
    }

    @MainActor
    func testUSBDisconnectStopsEngineInsteadOfBuiltInMic() async {
        let usb = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let headphones = AudioDevice(deviceID: 12, name: "External Headphones", uid: "hp-uid", inputChannels: 0, outputChannels: 2, sampleRate: 48000)

        let hardware = MockAudioHardware(devices: [usb, builtInMic, headphones], defaultInputID: 10, defaultOutputID: 12)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: defaults, stateDirectoryURL: makeStateDirectory())
        manager.startEngine()
        await waitUntil { manager.isRunning }
        XCTAssertTrue(manager.isRunning)

        hardware.simulateDeviceListChange([builtInMic, headphones])
        await waitUntil { manager.engineState.isError && !backend.isRunning }

        XCTAssertTrue(manager.engineState.isError)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.configureCount, 1, "The engine must not restart on the built-in microphone.")
    }

    @MainActor
    private func makeRunningManager() async -> (manager: AudioEngineManager, backend: MockAudioBackend, engine: NSObject) {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let engine = NSObject()
        backend.activeEngineID = ObjectIdentifier(engine)
        let manager = AudioEngineManager(
            hardware: MockAudioHardware(devices: [interface], defaultInputID: 10, defaultOutputID: 10),
            backend: backend,
            microphonePermission: MockMicrophonePermission(),
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: makeStateDirectory()
        )
        manager.activate()
        await waitUntil { manager.activeUnit != nil }
        manager.startEngine()
        await waitUntil { manager.isRunning }
        return (manager, backend, engine)
    }

    @MainActor
    func testEngineStoppedByAConfigurationChangeIsReportedInsteadOfShownAsActive() async {
        let rig = await makeRunningManager()
        let stopsWhileRunning = rig.backend.stopCount

        rig.backend.simulateEngineStoppingItself()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.engine)
        await waitUntil { rig.manager.engineState.isError }
        XCTAssertEqual(rig.manager.statusMessage, "Audio device configuration changed. Engine stopped.")
        XCTAssertNil(rig.manager.estimatedRoundTripLatencyMs)
        await waitUntil { rig.backend.stopCount > stopsWhileRunning }
        XCTAssertEqual(rig.backend.configureCount, 1)

        // Start brings the engine back deliberately
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        XCTAssertEqual(rig.backend.configureCount, 2)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testConfigurationChangeThatLeavesTheEngineRunningChangesNothing() async throws {
        let rig = await makeRunningManager()
        let stopsWhileRunning = rig.backend.stopCount

        // The engine is still running, so there is nothing to recover from
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: rig.engine)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(rig.manager.isRunning)

        // The notification is about another engine, not the active one
        rig.backend.simulateEngineStoppingItself()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: NSObject())
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertTrue(rig.manager.isRunning)
        XCTAssertEqual(rig.backend.stopCount, stopsWhileRunning)
        XCTAssertEqual(rig.backend.configureCount, 1)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testBuiltInMicAndSpeakersFlagFeedbackRisk() {
        let usb = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let headphones = AudioDevice(deviceID: 12, name: "External Headphones", uid: "hp-uid", inputChannels: 0, outputChannels: 2, sampleRate: 48000)

        let hardware = MockAudioHardware(devices: [usb, builtInMic, headphones], defaultInputID: 10, defaultOutputID: 12)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults, stateDirectoryURL: makeStateDirectory())
        XCTAssertEqual(manager.selectedInputDevice?.uid, "usb-scarlett")
        XCTAssertFalse(manager.hasAcousticFeedbackRisk)

        // Verify built-in mic + built-in speaker flags feedback risk
        let builtInSpeaker = AudioDevice(deviceID: 13, name: "MacBook Pro Speakers", uid: "BuiltInSpeakerDevice", inputChannels: 0, outputChannels: 2, sampleRate: 48000)
        manager.selectedInputDevice = builtInMic
        manager.selectedOutputDevice = builtInSpeaker
        XCTAssertTrue(manager.hasAcousticFeedbackRisk)
    }

    func testNotificationObserverTokenRemovesObserverWhenReleasedOffThread() {
        let name = Notification.Name("pl.tepper.PluckTests.\(UUID().uuidString)")
        let delivered = DispatchSemaphore(value: 0)
        let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            delivered.signal()
        }
        // Unmanaged so the final release happens on the background queue, not on this thread
        let token = Unmanaged.passRetained(NotificationObserverToken(observer))

        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertEqual(delivered.wait(timeout: .now()), .success, "The observer must fire while the token is alive.")

        let released = DispatchGroup()
        DispatchQueue.global().async(group: released) { token.release() }
        XCTAssertEqual(released.wait(timeout: .now() + 5.0), .success, "Releasing the token timed out or deadlocked.")

        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertEqual(delivered.wait(timeout: .now()), .timedOut, "Releasing the token must remove the observer.")
    }

    @MainActor
    func testMeterModelLogarithmicDBAndClip() {
        let meter = AudioMeterModel()
        XCTAssertEqual(AudioMeterModel.linearToDB(0.0), -60.0)
        XCTAssertEqual(AudioMeterModel.linearToDB(1.0), 0.0, accuracy: 0.01)

        meter.update(inputRMS: 0.5, inputPeak: 1.0, outputRMS: 0.25, outputPeak: 0.5)
        XCTAssertTrue(meter.inputClipped)
        XCTAssertFalse(meter.outputClipped)

        meter.clearInputClip()
        XCTAssertFalse(meter.inputClipped)
    }

    func testMultiOutputDetection() {
        let multiOutput = AudioDevice(
            deviceID: 999,
            name: "OBS Recorder",
            uid: "~:AMS2_StackedOutput:0",
            inputChannels: 0,
            outputChannels: 2,
            sampleRate: 48000
        )
        let standardDevice = AudioDevice(
            deviceID: 998,
            name: "BlackHole 2ch",
            uid: "BlackHole2ch_UID",
            inputChannels: 2,
            outputChannels: 2,
            sampleRate: 48000
        )
        XCTAssertTrue(multiOutput.isMultiOutput)
        XCTAssertFalse(standardDevice.isMultiOutput)
    }

    // MARK: - Engine Errors Beside a Loaded Editor

    @MainActor
    private func makeLoadedManager(
        devices: [AudioDevice]? = nil,
        microphonePermission: MicrophonePermissionProviding = MockMicrophonePermission()
    ) async -> (manager: AudioEngineManager, hardware: MockAudioHardware, backend: MockAudioBackend) {
        let interface = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: devices ?? [interface, builtInMic], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        let manager = AudioEngineManager(
            hardware: hardware,
            backend: backend,
            microphonePermission: microphonePermission,
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: makeStateDirectory()
        )
        manager.activate()
        await waitUntil { manager.activeUnit != nil }
        return (manager, hardware, backend)
    }

    @MainActor
    func testFailedStartIsReportedBesideTheLoadedEditorAndClearedByStop() async {
        let rig = await makeLoadedManager()
        XCTAssertNil(rig.manager.engineErrorMessage)

        rig.backend.shouldThrowOnStart = true
        rig.manager.startEngine()
        await waitUntil { rig.manager.engineState.isError }
        XCTAssertEqual(rig.manager.engineErrorMessage, "Start failed: Simulated start error")
        XCTAssertNotNil(rig.manager.activeUnit, "The editor stays loaded while the error is shown.")

        // Panic acknowledges the error
        rig.manager.stopEngine()
        XCTAssertNil(rig.manager.engineErrorMessage)

        // A successful start leaves nothing to report
        rig.backend.shouldThrowOnStart = false
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        XCTAssertNil(rig.manager.engineErrorMessage)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testStartWithoutDevicesIsReportedBesideTheLoadedEditor() async {
        let rig = await makeLoadedManager(devices: [])
        rig.manager.startEngine()
        await waitUntil { rig.manager.engineState.isError }
        XCTAssertEqual(rig.manager.engineErrorMessage, "Input or output device not selected.")
    }

    @MainActor
    func testMicrophoneDenialIsReportedBesideTheLoadedEditor() async {
        let rig = await makeLoadedManager(microphonePermission: MockDeniedMicrophonePermission())
        rig.manager.startEngine()
        XCTAssertEqual(rig.manager.engineErrorMessage, "Microphone access denied in System Settings.")
        XCTAssertTrue(rig.manager.micPermissionDenied)
        XCTAssertEqual(rig.backend.configureCount, 0)
    }

    @MainActor
    func testDeviceDisconnectIsReportedBesideTheLoadedEditor() async {
        let rig = await makeLoadedManager()
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }

        rig.hardware.simulateDeviceListChange(rig.hardware.getAllDevices().filter { $0.uid != "usb-scarlett" })
        await waitUntil { rig.manager.engineState.isError }
        XCTAssertEqual(rig.manager.engineErrorMessage, "Audio device 'Scarlett 2i2' disconnected. Engine stopped.")
        XCTAssertNotNil(rig.manager.activeUnit)
    }

    @MainActor
    func testPluginLoadFailureIsLeftToTheEditorPaneErrorView() async {
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        let manager = AudioEngineManager(hardware: MockAudioHardware(devices: []), backend: backend, userDefaults: makeIsolatedDefaults(), stateDirectoryURL: makeStateDirectory())
        manager.activate()
        await waitUntil { manager.engineState.isError }
        XCTAssertNil(manager.activeUnit)
        XCTAssertNil(manager.engineErrorMessage)
    }

    /// SwiftUI's accessibility nodes do not formally adopt `NSAccessibilityProtocol`, so they are queried by selector.
    private func accessibilityNodes(under element: Any) -> [NSObject] {
        let selector = #selector(NSAccessibilityProtocol.accessibilityChildren)
        guard let node = element as? NSObject, node.responds(to: selector),
              let children = node.perform(selector)?.takeUnretainedValue() as? [Any] else { return [] }
        return children.flatMap { child -> [NSObject] in
            guard let childNode = child as? NSObject else { return [] }
            return [childNode] + accessibilityNodes(under: childNode)
        }
    }

    private func accessibilityStrings(of node: NSObject) -> [String] {
        let selectors = [
            #selector(NSAccessibilityProtocol.accessibilityValue),
            #selector(NSAccessibilityProtocol.accessibilityLabel),
            #selector(NSAccessibilityProtocol.accessibilityTitle),
            #selector(NSAccessibilityProtocol.accessibilityRole)
        ]
        return selectors.compactMap { selector in
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue() as? String
        }
    }

    /// SwiftUI builds its accessibility nodes only after an accessibility client has queried the app.
    @MainActor
    private func waitForAccessibilityTree(of host: NSView) async {
        host.layoutSubtreeIfNeeded()
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
        await waitUntil { !accessibilityNodes(under: host).isEmpty }
    }

    @MainActor
    func testCollapsedSidebarShowsEngineErrorAboveTheLoadedEditor() async throws {
        // `@AppStorage` needs a real store; a throwaway suite keeps Pluck's own preferences untouched
        let viewDefaults = try makeSuiteDefaults()
        viewDefaults.set(true, forKey: ContentView.sidebarCollapsedKey)

        let rig = await makeLoadedManager()
        let loadedUnit = rig.manager.activeUnit
        let host = NSHostingView(rootView: ContentView(manager: rig.manager).defaultAppStorage(viewDefaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        await waitForAccessibilityTree(of: host)

        func visibleStrings() -> [String] { accessibilityNodes(under: host).flatMap(accessibilityStrings) }
        XCTAssertFalse(visibleStrings().contains("Audio Engine Error"))

        rig.backend.shouldThrowOnStart = true
        rig.manager.startEngine()
        await waitUntil { visibleStrings().contains("Audio Engine Error") }
        XCTAssertTrue(visibleStrings().contains("Start failed: Simulated start error"))
        XCTAssertTrue(visibleStrings().contains("Apple Delay"), "The stand-in unit's editor stays mounted next to the banner.")
        XCTAssertTrue(rig.manager.activeUnit === loadedUnit)

        // The banner's action brings the sidebar back, which then carries the error itself
        let showSidebar = try XCTUnwrap(accessibilityNodes(under: host).first {
            let strings = accessibilityStrings(of: $0)
            return strings.contains("Show Sidebar") && strings.contains(NSAccessibility.Role.button.rawValue)
        })
        let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        XCTAssertTrue(unsafeBitCast(showSidebar.method(for: press), to: Press.self)(showSidebar, press))
        await waitUntil { !visibleStrings().contains("Audio Engine Error") }
        XCTAssertFalse(viewDefaults.bool(forKey: ContentView.sidebarCollapsedKey))
        XCTAssertTrue(visibleStrings().contains { $0.contains("Simulated start error") })
    }

    @MainActor
    func testEngineErrorBannerExposesMessageAndActionsToAccessibility() async throws {
        let message = "Audio device 'Scarlett 2i2' disconnected. Engine stopped."
        var showSidebarRequests = 0
        let banner = EngineErrorBanner(message: message, offersPrivacySettings: true, showSidebar: { showSidebarRequests += 1 })
        let host = NSHostingView(rootView: banner)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        await waitForAccessibilityTree(of: host)

        let nodes = accessibilityNodes(under: host)
        let strings = nodes.map(accessibilityStrings)
        XCTAssertTrue(strings.contains { $0.contains(message) }, "The message must be readable, not only shown on hover: \(strings)")
        XCTAssertTrue(strings.contains { $0.contains("Open Privacy Settings") && $0.contains(NSAccessibility.Role.button.rawValue) })

        let showSidebar = try XCTUnwrap(nodes.first {
            let strings = accessibilityStrings(of: $0)
            return strings.contains("Show Sidebar") && strings.contains(NSAccessibility.Role.button.rawValue)
        })
        let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        XCTAssertTrue(unsafeBitCast(showSidebar.method(for: press), to: Press.self)(showSidebar, press))
        XCTAssertEqual(showSidebarRequests, 1)
    }

    // MARK: - Multi-Plugin Support Tests

    func testInitialPluginResolutionRules() {
        let both: [SupportedPlugin] = [.helixNative, .helixStadiumNative]

        // First launch with both installed: prefer Stadium unless legacy preset.plist exists
        XCTAssertEqual(
            SupportedPlugin.resolveInitialPlugin(available: both, savedRawValue: nil, hasLegacyHelixPreset: false),
            .helixStadiumNative
        )
        XCTAssertEqual(
            SupportedPlugin.resolveInitialPlugin(available: both, savedRawValue: nil, hasLegacyHelixPreset: true),
            .helixNative
        )

        // Saved preference wins when still installed
        XCTAssertEqual(
            SupportedPlugin.resolveInitialPlugin(available: both, savedRawValue: SupportedPlugin.helixNative.rawValue, hasLegacyHelixPreset: false),
            .helixNative
        )
        XCTAssertEqual(
            SupportedPlugin.resolveInitialPlugin(available: both, savedRawValue: SupportedPlugin.helixStadiumNative.rawValue, hasLegacyHelixPreset: true),
            .helixStadiumNative
        )

        // Saved preference removed -> fall back to remaining installed plugin
        XCTAssertEqual(
            SupportedPlugin.resolveInitialPlugin(available: [.helixStadiumNative], savedRawValue: SupportedPlugin.helixNative.rawValue, hasLegacyHelixPreset: true),
            .helixStadiumNative
        )

        // Neither installed -> nil
        XCTAssertNil(
            SupportedPlugin.resolveInitialPlugin(available: [], savedRawValue: SupportedPlugin.helixNative.rawValue, hasLegacyHelixPreset: true)
        )
    }

    func testMinimumEditorSizesPerPlugin() {
        XCTAssertEqual(SupportedPlugin.helixNative.minimumEditorSize, CGSize(width: 954, height: 425))
        XCTAssertEqual(SupportedPlugin.helixStadiumNative.minimumEditorSize, CGSize(width: 853, height: 600))
        // With no plugin installed, the placeholder gets the smallest minimum in each direction.
        XCTAssertEqual(SupportedPlugin.fallbackMinimumEditorSize, CGSize(width: 853, height: 425))
    }

    @MainActor
    func testManagerWithoutAStateDirectoryKeepsNoPresets() {
        let manager = AudioEngineManager(
            hardware: MockAudioHardware(devices: []),
            backend: MockAudioBackend(),
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: nil
        )
        XCTAssertNil(manager.pluginStateURL(for: .helixNative))
        XCTAssertNil(manager.pluginStateURL(for: .helixStadiumNative))
    }

    @MainActor
    func testWindowTitleAndSwitcherVisibilityByInstalledPlugins() throws {
        let tempDir = makeStateDirectory()

        let hardware = MockAudioHardware(devices: [])

        // Single plugin installed (Stadium only)
        let stadiumOnlyBackend = MockAudioBackend()
        stadiumOnlyBackend.availableSubTypes = [SupportedPlugin.helixStadiumNative.componentDescription.componentSubType]
        let managerSingle = AudioEngineManager(
            hardware: hardware,
            backend: stadiumOnlyBackend,
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: tempDir
        )
        XCTAssertTrue(managerSingle.hasAnySupportedPlugin)
        XCTAssertFalse(managerSingle.canSwitchPlugins)
        XCTAssertEqual(managerSingle.selectedPlugin, .helixStadiumNative)
        XCTAssertEqual(managerSingle.windowTitle, "Pluck — Helix Stadium Native")

        // Both installed without legacy preset -> defaults to Stadium, shows switcher, title is "Pluck"
        let bothBackend = MockAudioBackend()
        bothBackend.componentAvailable = true
        let managerBoth = AudioEngineManager(
            hardware: hardware,
            backend: bothBackend,
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: tempDir
        )
        XCTAssertTrue(managerBoth.canSwitchPlugins)
        XCTAssertEqual(managerBoth.selectedPlugin, .helixStadiumNative)
        XCTAssertEqual(managerBoth.windowTitle, "Pluck")
        XCTAssertNotEqual(
            managerBoth.pluginStateURL(for: .helixNative),
            managerBoth.pluginStateURL(for: .helixStadiumNative)
        )

        // Both installed WITH legacy preset.plist -> defaults to Helix Native
        let legacyURL = tempDir.appendingPathComponent("preset.plist")
        try Data().write(to: legacyURL)
        let managerLegacy = AudioEngineManager(
            hardware: hardware,
            backend: bothBackend,
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: tempDir
        )
        XCTAssertEqual(managerLegacy.selectedPlugin, .helixNative)
    }

    @MainActor
    func testPluginSelectionPersistenceRescanAndDiagnostics() throws {
        let tempDir = makeStateDirectory()

        let hardware = MockAudioHardware(devices: [])
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        // Start with no plugins installed
        let manager = AudioEngineManager(
            hardware: hardware,
            backend: backend,
            userDefaults: defaults,
            stateDirectoryURL: tempDir
        )
        XCTAssertFalse(manager.hasAnySupportedPlugin)

        // Simulate installing both plugins and rescanning
        backend.componentAvailable = true
        manager.rescanPlugins()
        XCTAssertTrue(manager.hasAnySupportedPlugin)
        XCTAssertTrue(manager.canSwitchPlugins)
        XCTAssertEqual(manager.selectedPlugin, .helixStadiumNative)

        // Switch to Helix Native and verify UserDefaults + diagnostics
        manager.selectPlugin(.helixNative)
        XCTAssertEqual(manager.selectedPlugin, .helixNative)
        XCTAssertEqual(defaults.string(forKey: "pluck.selectedPlugin"), SupportedPlugin.helixNative.rawValue)

        let report = manager.buildDiagnosticsReport()
        XCTAssertTrue(report.contains("Active Plugin: Helix Native"))
        XCTAssertTrue(report.contains("Installed Plugins: Helix Native, Helix Stadium Native"))
        XCTAssertTrue(report.contains("Plugin:"))
    }

    // MARK: - Plugin Isolation

    private static let stadiumSubType = SupportedPlugin.helixStadiumNative.componentDescription.componentSubType
    private static let nativeSubType = SupportedPlugin.helixNative.componentDescription.componentSubType
    private static let selectedPluginKey = "pluck.selectedPlugin"

    @MainActor
    private func makeIsolationRig(
        standIn: Bool = true,
        pluginGuard: PluginProcessGuard = PluginProcessGuard(),
        defaults: UserDefaults? = nil,
        stateDirectory: URL? = nil
    ) -> (manager: AudioEngineManager, backend: MockAudioBackend, hardware: MockAudioHardware, defaults: UserDefaults, stateDirectory: URL) {
        let directory = stateDirectory ?? makeStateDirectory()
        let dev = AudioDevice(deviceID: 10, name: "Interface", uid: "if-uid", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = standIn
        let userDefaults = defaults ?? makeIsolatedDefaults()
        let hardware = MockAudioHardware(devices: [dev], defaultInputID: 10, defaultOutputID: 10)
        let manager = AudioEngineManager(
            hardware: hardware,
            backend: backend,
            pluginGuard: pluginGuard,
            microphonePermission: MockMicrophonePermission(),
            userDefaults: userDefaults,
            stateDirectoryURL: directory
        )
        return (manager, backend, hardware, userDefaults, directory)
    }

    private func delayTime(inPresetAt url: URL) throws -> TimeInterval {
        let data = try Data(contentsOf: url)
        let state = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let unit = AVAudioUnitDelay()
        unit.auAudioUnit.fullState = state
        return unit.delayTime
    }

    @MainActor
    func testSwitchingToTheOtherPluginRelaunchesInsteadOfLoadingItInProcess() async throws {
        let rig = makeIsolationRig()
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return true
        }

        rig.manager.activate()
        XCTAssertEqual(rig.manager.pluginReservedForProcess, .helixStadiumNative)
        await waitUntil { rig.manager.activeUnit != nil }
        let loadedUnit = try XCTUnwrap(rig.manager.activeUnit)

        // Re-selecting the loaded plugin neither relaunches nor reloads
        rig.manager.selectPlugin(.helixStadiumNative)
        XCTAssertEqual(relaunches, 0)

        // Switching to the other plugin saves the choice and relaunches, leaving this process's plugin alone
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(relaunches, 1)
        XCTAssertTrue(rig.manager.isRelaunching)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixNative)
        XCTAssertEqual(rig.defaults.string(forKey: Self.selectedPluginKey), SupportedPlugin.helixNative.rawValue)
        XCTAssertTrue(rig.manager.activeUnit === loadedUnit)
        XCTAssertEqual(rig.manager.pluginReservedForProcess, .helixStadiumNative)

        // Until the process exits, nothing may start, switch or rescan, but panic still stops audio
        rig.manager.startEngine()
        rig.manager.selectPlugin(.helixStadiumNative)
        rig.manager.rescanPlugins()
        let stopsBeforePanic = rig.backend.stopCount
        rig.manager.stopEngine()
        await waitUntil { rig.backend.stopCount > stopsBeforePanic }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(rig.manager.isRunning)
        XCTAssertFalse(rig.manager.engineState.isError)
        XCTAssertTrue(rig.manager.activeUnit === loadedUnit)
        XCTAssertEqual(rig.backend.configureCount, 0)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixNative)
        XCTAssertEqual(relaunches, 1)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
    }

    @MainActor
    func testRelaunchSavesPresetBeforeHandlerAndNextLaunchRestoresEachPlugin() async throws {
        let rig = makeIsolationRig()
        let stadiumPresetURL = try XCTUnwrap(rig.manager.pluginStateURL(for: .helixStadiumNative))
        let nativePresetURL = try XCTUnwrap(rig.manager.pluginStateURL(for: .helixNative))

        // A Native preset from an earlier session, distinct from what Stadium is about to save
        let earlierNativeUnit = AVAudioUnitDelay()
        earlierNativeUnit.delayTime = 0.25
        let earlierNativeState = try XCTUnwrap(earlierNativeUnit.auAudioUnit.fullState)
        try PropertyListSerialization.data(fromPropertyList: earlierNativeState, format: .binary, options: 0).write(to: nativePresetURL)

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }
        let stadiumUnit = try XCTUnwrap(rig.manager.activeUnit as? AVAudioUnitDelay)
        stadiumUnit.delayTime = 0.5

        var stadiumDelaySeenByHandler: TimeInterval?
        rig.manager.relaunchHandler = {
            stadiumDelaySeenByHandler = try? self.delayTime(inPresetAt: stadiumPresetURL)
            return true
        }
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(try XCTUnwrap(stadiumDelaySeenByHandler), 0.5, accuracy: 0.001)

        // The next process loads Native with its own preset and leaves Stadium's untouched
        let relaunched = makeIsolationRig(defaults: rig.defaults, stateDirectory: rig.stateDirectory)
        relaunched.manager.activate()
        await waitUntil { relaunched.manager.activeUnit != nil }
        XCTAssertEqual(relaunched.manager.loadedPlugin, .helixNative)
        XCTAssertEqual(relaunched.backend.instantiatedSubTypes, [Self.nativeSubType])
        let nativeUnit = try XCTUnwrap(relaunched.manager.activeUnit as? AVAudioUnitDelay)
        XCTAssertEqual(nativeUnit.delayTime, 0.25, accuracy: 0.001)
        XCTAssertEqual(try delayTime(inPresetAt: stadiumPresetURL), 0.5, accuracy: 0.001)
    }

    @MainActor
    func testFailedInitialLoadThenSelectingOtherPluginRelaunches() async throws {
        let rig = makeIsolationRig(standIn: false)
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return true
        }

        rig.manager.activate()
        await waitUntil { rig.manager.engineState.isError }
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])

        // The failed attempt may have registered Stadium's classes, so Native needs a new process
        rig.backend.returnsStandInUnit = true
        rig.manager.selectPlugin(.helixNative)
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(relaunches, 1)
        XCTAssertEqual(rig.manager.pluginReservedForProcess, .helixStadiumNative)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
    }

    @MainActor
    func testSelectingOtherPluginBeforeFirstLoadStartsStillRelaunches() async throws {
        let rig = makeIsolationRig()
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return false
        }

        // The worker is held before it reaches the loader, but activation already reserved Stadium
        let activationGate = DispatchSemaphore(value: 0)
        rig.hardware.activationGate = activationGate
        rig.manager.activate()
        rig.manager.selectPlugin(.helixNative)
        activationGate.signal()
        XCTAssertEqual(relaunches, 1)

        await waitUntil { rig.manager.activeUnit != nil }
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
    }

    @MainActor
    func testFailedRelaunchThenStartKeepsTheLoadedPlugin() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let rig = makeIsolationRig(defaults: defaults)
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return false
        }

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }
        let loadedUnit = try XCTUnwrap(rig.manager.activeUnit)

        // The relaunch cannot be scheduled, so the selection and saved preference roll back
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(relaunches, 1)
        XCTAssertFalse(rig.manager.isRelaunching)
        XCTAssertTrue(rig.manager.engineState.isError)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)
        XCTAssertEqual(defaults.string(forKey: Self.selectedPluginKey), SupportedPlugin.helixStadiumNative.rawValue)

        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }

        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        XCTAssertTrue(rig.manager.activeUnit === loadedUnit)

        // Asking again retries the relaunch instead of being swallowed as already selected
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(relaunches, 2)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testFailedRelaunchWithoutSavedPreferenceLeavesNoneBehind() async throws {
        let rig = makeIsolationRig()
        rig.manager.relaunchHandler = { false }

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }
        rig.manager.selectPlugin(.helixNative)

        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)
        XCTAssertNil(rig.defaults.string(forKey: Self.selectedPluginKey))
    }

    @MainActor
    func testRescanAfterUninstallThenStartDoesNotLoadOtherPlugin() async throws {
        let rig = makeIsolationRig()
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return false
        }

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }
        let loadedUnit = try XCTUnwrap(rig.manager.activeUnit)

        // Stadium is uninstalled while loaded, leaving Native as the only fallback
        rig.backend.availableSubTypes = [Self.nativeSubType]
        rig.manager.rescanPlugins()
        XCTAssertEqual(relaunches, 1)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)

        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }

        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        XCTAssertTrue(rig.manager.activeUnit === loadedUnit)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testMissingRelaunchHandlerRefusesToSwitchPlugins() async throws {
        let rig = makeIsolationRig()

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }

        rig.manager.selectPlugin(.helixNative)
        XCTAssertFalse(rig.manager.isRelaunching)
        XCTAssertTrue(rig.manager.engineState.isError)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)
        XCTAssertNil(rig.defaults.string(forKey: Self.selectedPluginKey))

        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    @MainActor
    func testRetryingTheSamePluginAfterFailedLoadStaysInProcess() async throws {
        let rig = makeIsolationRig(standIn: false)
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return true
        }

        rig.manager.activate()
        await waitUntil { rig.manager.engineState.isError }

        rig.backend.returnsStandInUnit = true
        rig.manager.retryLoadingPlugin()
        await waitUntil { rig.manager.activeUnit != nil }

        XCTAssertEqual(relaunches, 0)
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType, Self.stadiumSubType])
    }

    @MainActor
    func testStaleLoadCompletionKeepsTheReservation() async throws {
        let rig = makeIsolationRig()
        rig.backend.defersInstantiation = true
        var relaunches = 0
        rig.manager.relaunchHandler = {
            relaunches += 1
            return false
        }

        // Two attempts at Stadium are in flight; the first is superseded and will complete stale
        rig.manager.activate()
        await waitUntil { rig.backend.deferredInstantiationCount == 1 }
        rig.manager.selectPlugin(.helixStadiumNative)
        await waitUntil { rig.backend.deferredInstantiationCount == 2 }

        // Native is refused while Stadium is still loading
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(relaunches, 1)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)

        rig.backend.completeNextInstantiation()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(rig.manager.activeUnit)
        XCTAssertEqual(rig.manager.pluginReservedForProcess, .helixStadiumNative)

        rig.backend.completeNextInstantiation()
        await waitUntil { rig.manager.activeUnit != nil }
        XCTAssertEqual(rig.manager.loadedPlugin, .helixStadiumNative)
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType, Self.stadiumSubType])
    }

    @MainActor
    func testWorkerNeverAsksBackendForPluginTheProcessIsNotReservedFor() async throws {
        // Another loader in this process already attempted Native
        let pluginGuard = PluginProcessGuard()
        pluginGuard.reserve(.helixNative)
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let rig = makeIsolationRig(pluginGuard: pluginGuard, defaults: defaults)

        rig.manager.activate()
        await waitUntil { rig.manager.engineState.isError }

        XCTAssertEqual(rig.backend.instantiatedSubTypes, [])
        XCTAssertNil(rig.manager.activeUnit)
        XCTAssertEqual(pluginGuard.reservedPlugin, .helixNative)
    }

    func testPluginProcessGuardReservesBeforeCallingTheLoader() {
        let pluginGuard = PluginProcessGuard()
        XCTAssertNil(pluginGuard.reservedPlugin)

        var reservationSeenByLoader: SupportedPlugin?
        var loadedSubTypes: [OSType] = []
        pluginGuard.instantiate(.helixStadiumNative, using: { desc, completion in
            reservationSeenByLoader = pluginGuard.reservedPlugin
            loadedSubTypes.append(desc.componentSubType)
            completion(AVAudioUnitDelay(), nil)
        }, completion: { _, _ in })

        XCTAssertEqual(reservationSeenByLoader, .helixStadiumNative)
        XCTAssertEqual(loadedSubTypes, [Self.stadiumSubType])
    }

    func testPluginProcessGuardKeepsReservationAfterFailedAndStaleLoads() {
        let pluginGuard = PluginProcessGuard()
        let loadedSubTypes = LockedBox<[OSType]>([])
        let pendingCompletions = LockedBox<[@Sendable (AVAudioUnit?, Error?) -> Void]>([])
        let loader: PluginProcessGuard.Loader = { desc, completion in
            loadedSubTypes.mutate { $0.append(desc.componentSubType) }
            pendingCompletions.mutate { $0.append(completion) }
        }
        let results = LockedBox<[String]>([])
        let record: @Sendable (AVAudioUnit?, Error?) -> Void = { unit, error in
            if let reserved = error as? PluginProcessReservedError {
                results.mutate { $0.append("refused:\(reserved.reserved.rawValue)") }
            } else {
                results.mutate { $0.append(unit == nil ? "failed" : "loaded") }
            }
        }

        // The first attempt is still in flight when the other plugin is requested
        pluginGuard.instantiate(.helixStadiumNative, using: loader, completion: record)
        pluginGuard.instantiate(.helixNative, using: loader, completion: record)
        XCTAssertEqual(results.value, ["refused:helix-stadium-native"])

        // The first attempt fails late; the process stays reserved for it
        pendingCompletions.value[0](nil, NSError(domain: "Test", code: -1))
        XCTAssertEqual(pluginGuard.reservedPlugin, .helixStadiumNative)
        pluginGuard.instantiate(.helixNative, using: loader, completion: record)
        XCTAssertEqual(results.value, ["refused:helix-stadium-native", "failed", "refused:helix-stadium-native"])

        // Retrying the reserved plugin reaches the loader again
        pluginGuard.instantiate(.helixStadiumNative, using: loader, completion: record)
        XCTAssertEqual(loadedSubTypes.value, [Self.stadiumSubType, Self.stadiumSubType])
    }

    func testPluginProcessGuardLetsOnlyOnePluginReachTheLoaderConcurrently() {
        let pluginGuard = PluginProcessGuard()
        let loadedSubTypes = LockedBox<[OSType]>([])
        let refusals = LockedBox<Int>(0)
        let attempts = 200

        DispatchQueue.concurrentPerform(iterations: attempts) { index in
            let plugin: SupportedPlugin = index.isMultiple(of: 2) ? .helixNative : .helixStadiumNative
            pluginGuard.instantiate(plugin, using: { desc, completion in
                loadedSubTypes.mutate { $0.append(desc.componentSubType) }
                completion(nil, nil)
            }, completion: { _, error in
                if error is PluginProcessReservedError {
                    refusals.mutate { $0 += 1 }
                }
            })
        }

        let reserved = try? XCTUnwrap(pluginGuard.reservedPlugin)
        XCTAssertEqual(Set(loadedSubTypes.value), [reserved?.componentDescription.componentSubType])
        XCTAssertEqual(loadedSubTypes.value.count, attempts / 2)
        XCTAssertEqual(refusals.value, attempts / 2)
    }

    @MainActor
    func testAbandoningScheduledRelaunchRestoresSelectionAndAllowsStart() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let rig = makeIsolationRig(defaults: defaults)
        rig.manager.relaunchHandler = { true }

        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }

        // Nothing is pending yet, so there is nothing to abandon
        rig.manager.abandonRelaunch()
        XCTAssertFalse(rig.manager.engineState.isError)

        // The relaunch was scheduled, but Pluck is still running when the helper's deadline passes
        rig.manager.selectPlugin(.helixNative)
        XCTAssertTrue(rig.manager.isRelaunching)
        rig.manager.abandonRelaunch()

        XCTAssertFalse(rig.manager.isRelaunching)
        XCTAssertTrue(rig.manager.engineState.isError)
        XCTAssertEqual(rig.manager.selectedPlugin, .helixStadiumNative)
        XCTAssertEqual(defaults.string(forKey: Self.selectedPluginKey), SupportedPlugin.helixStadiumNative.rawValue)

        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        XCTAssertEqual(rig.backend.instantiatedSubTypes, [Self.stadiumSubType])
        rig.manager.stopEngineSynchronouslyForTermination()
    }

    // MARK: - Resume Hint After a Plugin Switch

    private static let resumeHintKey = "pluck.resumeHintPlugin"

    @MainActor
    func testSwitchWhileRunningShowsResumeHintOnceAfterRelaunchAndNeverStartsAudio() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let first = try makeIsolationRig(defaults: defaults)
        first.manager.relaunchHandler = { true }
        first.manager.activate()
        await waitUntil { first.manager.activeUnit != nil }
        XCTAssertFalse(first.manager.showsResumeHint)
        first.manager.startEngine()
        await waitUntil { first.manager.isRunning }

        first.manager.selectPlugin(.helixNative)
        XCTAssertTrue(first.manager.isRelaunching)
        first.manager.stopEngineSynchronouslyForTermination()

        // The relaunched process loads the other plugin and shows the hint, with audio still stopped
        let second = try makeIsolationRig(defaults: defaults, stateDirectory: first.stateDirectory)
        second.manager.activate()
        await waitUntil { second.manager.activeUnit != nil }
        XCTAssertEqual(second.manager.engineState, .ready(.helixNative, stoppedForSwitch: true))
        XCTAssertTrue(second.manager.showsResumeHint)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(second.manager.isRunning)
        XCTAssertEqual(second.backend.configureCount, 0)

        // Dismissing the hint leaves the engine stopped
        second.manager.dismissResumeHint()
        XCTAssertEqual(second.manager.engineState, .ready(.helixNative, stoppedForSwitch: false))
        XCTAssertEqual(second.backend.configureCount, 0)

        // A later, unrelated launch has no hint
        let third = try makeIsolationRig(defaults: defaults, stateDirectory: first.stateDirectory)
        third.manager.activate()
        await waitUntil { third.manager.activeUnit != nil }
        XCTAssertEqual(third.manager.engineState, .ready(.helixNative, stoppedForSwitch: false))
    }

    @MainActor
    func testSwitchWhileIdleLeavesNoResumeHint() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let first = try makeIsolationRig(defaults: defaults)
        first.manager.relaunchHandler = { true }
        first.manager.activate()
        await waitUntil { first.manager.activeUnit != nil }

        first.manager.selectPlugin(.helixNative)
        XCTAssertTrue(first.manager.isRelaunching)
        XCTAssertNil(defaults.string(forKey: Self.resumeHintKey))

        let second = try makeIsolationRig(defaults: defaults, stateDirectory: first.stateDirectory)
        second.manager.activate()
        await waitUntil { second.manager.activeUnit != nil }
        XCTAssertEqual(second.manager.engineState, .ready(.helixNative, stoppedForSwitch: false))
    }

    @MainActor
    func testRelaunchThatDoesNotHappenTakesTheResumeHintBack() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        let rig = try makeIsolationRig(defaults: defaults)
        var relaunchCanBeScheduled = false
        rig.manager.relaunchHandler = { relaunchCanBeScheduled }
        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }

        // The relaunch could not be scheduled
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        rig.manager.selectPlugin(.helixNative)
        XCTAssertFalse(rig.manager.isRelaunching)
        XCTAssertNil(defaults.string(forKey: Self.resumeHintKey))

        // The relaunch was scheduled, then abandoned because Pluck never quit
        relaunchCanBeScheduled = true
        rig.manager.startEngine()
        await waitUntil { rig.manager.isRunning }
        rig.manager.selectPlugin(.helixNative)
        XCTAssertEqual(defaults.string(forKey: Self.resumeHintKey), SupportedPlugin.helixNative.rawValue)
        rig.manager.abandonRelaunch()
        XCTAssertNil(defaults.string(forKey: Self.resumeHintKey))
        rig.manager.stopEngineSynchronouslyForTermination()

        // The next launch is an ordinary one
        let next = try makeIsolationRig(defaults: defaults, stateDirectory: rig.stateDirectory)
        next.manager.activate()
        await waitUntil { next.manager.activeUnit != nil }
        XCTAssertEqual(next.manager.engineState, .ready(.helixStadiumNative, stoppedForSwitch: false))
    }

    @MainActor
    func testResumeHintForAPluginThatDoesNotLoadIsDiscarded() async throws {
        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixStadiumNative.rawValue, forKey: Self.selectedPluginKey)
        defaults.set(SupportedPlugin.helixNative.rawValue, forKey: Self.resumeHintKey)

        let rig = try makeIsolationRig(defaults: defaults)
        rig.manager.activate()
        await waitUntil { rig.manager.activeUnit != nil }
        XCTAssertEqual(rig.manager.engineState, .ready(.helixStadiumNative, stoppedForSwitch: false))
        XCTAssertNil(defaults.string(forKey: Self.resumeHintKey))
    }

    @MainActor
    func testCollapsedSidebarShowsResumeHintAboveTheEditorUntilDismissed() async throws {
        let viewDefaults = try makeSuiteDefaults()
        viewDefaults.set(true, forKey: ContentView.sidebarCollapsedKey)

        let defaults = makeIsolatedDefaults()
        defaults.set(SupportedPlugin.helixNative.rawValue, forKey: Self.selectedPluginKey)
        defaults.set(SupportedPlugin.helixNative.rawValue, forKey: Self.resumeHintKey)
        let rig = try makeIsolationRig(defaults: defaults)

        let host = NSHostingView(rootView: ContentView(manager: rig.manager).defaultAppStorage(viewDefaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        rig.manager.activate()
        await waitUntil { rig.manager.showsResumeHint }
        await waitForAccessibilityTree(of: host)

        func visibleStrings() -> [String] { accessibilityNodes(under: host).flatMap(accessibilityStrings) }
        await waitUntil { visibleStrings().contains("Engine Stopped") }
        XCTAssertTrue(visibleStrings().contains(rig.manager.statusMessage))
        XCTAssertTrue(rig.manager.statusMessage.contains("Ctrl+Space"))

        let dismiss = try XCTUnwrap(accessibilityNodes(under: host).first {
            let strings = accessibilityStrings(of: $0)
            return strings.contains("Dismiss") && strings.contains(NSAccessibility.Role.button.rawValue)
        })
        let press = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        XCTAssertTrue(unsafeBitCast(dismiss.method(for: press), to: Press.self)(dismiss, press))
        await waitUntil { !visibleStrings().contains("Engine Stopped") }
        XCTAssertFalse(rig.manager.isRunning)
        XCTAssertEqual(rig.backend.configureCount, 0)
    }

    // MARK: - App Relauncher

    private func makeDisposableProcess() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        addTeardownBlock {
            if process.isRunning {
                process.terminate()
            }
        }
        return process
    }

    /// A stand-in for `open` that appends a line to a file each time it runs.
    private func makeFakeOpener() -> (command: [String], openCount: () -> Int) {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("PluckTests-opened-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: marker) }
        let command = ["/bin/sh", "-c", "echo opened >> \"$0\"", marker.path]
        return (command, { (try? String(contentsOf: marker, encoding: .utf8))?.split(separator: "\n").count ?? 0 })
    }

    private func makeRelauncher(waitingFor process: Process, openCommand: [String], timeout: TimeInterval = 10) -> AppRelauncher {
        nonisolated(unsafe) let relauncher = AppRelauncher(
            processIdentifier: process.processIdentifier,
            openCommand: openCommand,
            timeout: timeout,
            diagnosticCommand: "/usr/bin/true",
            capturesStandardError: true
        )
        addTeardownBlock { relauncher.cancel() }
        return relauncher
    }

    func testRelauncherReopensOnceAfterTheProcessExits() throws {
        let process = try makeDisposableProcess()
        let opener = makeFakeOpener()
        let relauncher = makeRelauncher(waitingFor: process, openCommand: opener.command)
        try relauncher.start()

        // Nothing opens while the process is still shutting down
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(opener.openCount(), 0)

        process.terminate()
        process.waitUntilExit()
        XCTAssertEqual(relauncher.waitForOutcome(), .reopened)
        XCTAssertEqual(opener.openCount(), 1)
    }

    func testRelauncherGivesUpAfterTimeoutAndNeverReopens() throws {
        let process = try makeDisposableProcess()
        let opener = makeFakeOpener()
        let relauncher = makeRelauncher(waitingFor: process, openCommand: opener.command, timeout: 0.3)
        try relauncher.start()

        XCTAssertEqual(relauncher.waitForOutcome(), .timedOut)
        XCTAssertTrue(process.isRunning, "The helper must never signal the process it waits for.")
        XCTAssertEqual(opener.openCount(), 0)
        XCTAssertTrue(relauncher.standardErrorOutput().contains("giving up without reopening"))

        // Quitting later, after the deadline, does not reopen anything
        process.terminate()
        process.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(opener.openCount(), 0)
    }

    func testCancelledRelauncherNeverReopens() throws {
        let process = try makeDisposableProcess()
        let opener = makeFakeOpener()
        let relauncher = makeRelauncher(waitingFor: process, openCommand: opener.command)
        try relauncher.start()

        relauncher.cancel()
        XCTAssertEqual(relauncher.waitForOutcome(), .cancelled)
        XCTAssertTrue(process.isRunning)

        process.terminate()
        process.waitUntilExit()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(opener.openCount(), 0)
    }

    func testRelauncherReportsOpenerFailure() throws {
        let process = try makeDisposableProcess()
        let relauncher = makeRelauncher(waitingFor: process, openCommand: ["/usr/bin/false"])
        try relauncher.start()

        process.terminate()
        process.waitUntilExit()
        XCTAssertEqual(relauncher.waitForOutcome(), .openFailed)
        XCTAssertTrue(relauncher.standardErrorOutput().contains("could not reopen the app"))
    }

    func testRelauncherStartThrowsWhenTheHelperCannotLaunch() throws {
        let process = try makeDisposableProcess()
        let relauncher = AppRelauncher(
            processIdentifier: process.processIdentifier,
            openCommand: ["/usr/bin/true"],
            shellURL: URL(fileURLWithPath: "/nonexistent/sh")
        )
        XCTAssertThrowsError(try relauncher.start())
    }

    // MARK: - MIDI Support Tests

    func testMIDIMessageParsingFormattingAndUMPWordSkipping() throws {
        // 3-byte Control Change: Ch 1, CC 69 = 2 (Helix Snapshot 3)
        let ccWord: UInt32 = (0x2 << 28) | (0xB0 << 16) | (69 << 8) | 2
        let cc = try XCTUnwrap(MIDIMessage.parse(umpWord: ccWord))
        XCTAssertEqual(cc.byteCount, 3)
        XCTAssertEqual(cc.channel, 1)
        XCTAssertEqual(cc.shortDescription, "Ch 1 · CC 69 = 2")
        XCTAssertEqual(cc.helixHint, "Helix Snapshot 3")
        XCTAssertTrue(cc.detailTooltip.contains("Helix Snapshot 3"))

        // 2-byte Program Change: Ch 16, PC 12
        let pcWord: UInt32 = (0x2 << 28) | (0xCF << 16) | (12 << 8) | 99
        let pc = try XCTUnwrap(MIDIMessage.parse(umpWord: pcWord))
        XCTAssertEqual(pc.byteCount, 2)
        XCTAssertEqual(pc.channel, 16)
        XCTAssertEqual(pc.data1, 12)
        XCTAssertEqual(pc.data2, 0)
        XCTAssertEqual(pc.shortDescription, "Ch 16 · PC 12")
        XCTAssertEqual(pc.helixHint, "Helix Preset (PC 12)")

        // 2-byte Channel Pressure
        let cp = try XCTUnwrap(MIDIMessage.parse(status: 0xD2, data1: 77, data2: 55))
        XCTAssertEqual(cp.byteCount, 2)
        XCTAssertEqual(cp.channel, 3)
        XCTAssertEqual(cp.data2, 0)

        // Note On velocity 0 formats as Note Off
        let noteOffByVel = try XCTUnwrap(MIDIMessage.parse(status: 0x90, data1: 60, data2: 0))
        XCTAssertEqual(noteOffByVel.byteCount, 3)
        XCTAssertEqual(noteOffByVel.shortDescription, "Ch 1 · Note C4 off")

        // System Real-Time (Clock 0xF8, Active Sensing 0xFE) and SysEx (0xF0) are ignored
        XCTAssertNil(MIDIMessage.parse(status: 0xF8, data1: 0, data2: 0))
        XCTAssertNil(MIDIMessage.parse(status: 0xFE, data1: 0, data2: 0))
        XCTAssertNil(MIDIMessage.parse(status: 0xF0, data1: 0, data2: 0))

        // Multi-word SysEx7 (MT 0x3 = 2 words) whose 2nd word begins with nibble 0x2 must NOT parse as Channel Voice!
        let sysexWord0: UInt32 = 0x3006_7E7F
        let sysexWord1FakeMT2: UInt32 = (0x2 << 28) | (0xB0 << 16) | (68 << 8) | 127
        let clockWord: UInt32 = (0x1 << 28) | (0xF8 << 16)
        let validCCWord: UInt32 = (0x2 << 28) | (0xB0 << 16) | (68 << 8) | 127

        var decoded: [MIDIMessage] = []
        MIDIMessage.decodeUMPWords([sysexWord0, sysexWord1FakeMT2, clockWord, validCCWord]) { decoded.append($0) }
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.data1, 68)
        XCTAssertEqual(decoded.first?.helixHint, "Helix Tuner On (hardware only — use Learn)")

        // Hardware-only Helix defaults are flagged; commands Native handles directly are not
        XCTAssertEqual(MIDIMessage.controlChange(channel: 1, controller: 49, value: 127).helixHint, "Helix Footswitch 1 (hardware only — use Learn)")
        XCTAssertEqual(MIDIMessage.controlChange(channel: 1, controller: 64, value: 127).helixHint, "Helix Tap Tempo (hardware only — use Learn)")
        XCTAssertEqual(MIDIMessage.controlChange(channel: 1, controller: 32, value: 1).helixHint, "Helix Setlist 2 (send PC after)")
        XCTAssertEqual(MIDIMessage.controlChange(channel: 1, controller: 2, value: 64).helixHint, "Helix EXP 2 (hardware only — use Learn)")
        XCTAssertEqual(MIDIMessage.controlChange(channel: 1, controller: 69, value: 8).helixHint, "Helix Next Snapshot")

        // RefCon packing preserves endpointRef and negative uniqueIDs cleanly
        let packed = SystemMIDIHardware.packRefCon(endpointRef: 42, uniqueID: -123456)
        let (ep, uid) = SystemMIDIHardware.unpackRefCon(packed)
        XCTAssertEqual(ep, 42)
        XCTAssertEqual(uid, -123456)
    }

    @MainActor
    func testMIDISelectionPersistenceAndRouting() {
        let pedalA = MIDISource(endpointRef: 101, uniqueID: 5001, name: "MC6 Pro")
        let pedalB = MIDISource(endpointRef: 102, uniqueID: 5002, name: "Scarlett MIDI")
        let hw = MockMIDIHardware(sources: [pedalA, pedalB])
        let defaults = makeIsolatedDefaults()

        let midi = MIDIManager(hardware: hw, userDefaults: defaults)
        XCTAssertEqual(midi.selection, .allDevices)
        midi.activate()
        XCTAssertEqual(hw.connectedSources, [pedalA, pedalB])

        // Isolate virtual port: disconnects hardware sources
        midi.selection = .virtualPort
        XCTAssertEqual(hw.connectedSources, [])

        // Select specific hardware device
        midi.selection = .device(uniqueID: pedalA.uniqueID, name: pedalA.name)
        XCTAssertEqual(hw.connectedSources, [pedalA])
        XCTAssertNil(midi.disconnectedSelectedDevice)

        // Restore in a fresh manager instance
        let restored = MIDIManager(hardware: hw, userDefaults: defaults)
        XCTAssertEqual(restored.selection, .device(uniqueID: pedalA.uniqueID, name: pedalA.name))
        restored.activate()
        XCTAssertEqual(hw.connectedSources, [pedalA])

        // Off disconnects hardware and persists
        restored.selection = .off
        XCTAssertEqual(hw.connectedSources, [])
        let restoredOff = MIDIManager(hardware: hw, userDefaults: defaults)
        XCTAssertEqual(restoredOff.selection, .off)

        midi.stop()
        restored.stop()
    }

    @MainActor
    func testMIDIHotPlugDisconnectAndNameFallbackReconnect() {
        let cheapCable = MIDISource(endpointRef: 201, uniqueID: 0, name: "USB MIDI Interface")
        let hw = MockMIDIHardware(sources: [cheapCable])
        let defaults = makeIsolatedDefaults()

        let midi = MIDIManager(hardware: hw, userDefaults: defaults)
        midi.activate()
        midi.selection = .device(uniqueID: 0, name: cheapCable.name)
        XCTAssertEqual(hw.connectedSources, [cheapCable])
        XCTAssertNil(midi.disconnectedSelectedDevice)

        // Unplug device: keeps saved preference and surfaces Disconnected state
        hw.sources = []
        midi.refreshSources()
        XCTAssertEqual(hw.connectedSources, [])
        XCTAssertEqual(midi.disconnectedSelectedDevice?.name, cheapCable.name)
        XCTAssertEqual(midi.selection, .device(uniqueID: 0, name: cheapCable.name))

        // Replug on a new endpointRef with uniqueID == 0: matches by displayName and reconnects
        let replugged = MIDISource(endpointRef: 305, uniqueID: 0, name: "USB MIDI Interface")
        hw.sources = [replugged]
        midi.refreshSources()
        XCTAssertNil(midi.disconnectedSelectedDevice)
        XCTAssertEqual(hw.connectedSources, [replugged])

        midi.stop()
    }

    @MainActor
    func testMIDIForwardingLifecycleDiagnosticsAndTestMIDI() throws {
        let pedal = MIDISource(endpointRef: 11, uniqueID: 777, name: "Airstep")
        let midiHW = MockMIDIHardware(sources: [pedal])
        let inputDev = AudioDevice(deviceID: 1, name: "Guitar In", uid: "in-1", inputChannels: 2, outputChannels: 0, sampleRate: 48000, isMultiOutput: false)
        let outputDev = AudioDevice(deviceID: 2, name: "Headphones", uid: "out-1", inputChannels: 0, outputChannels: 2, sampleRate: 48000, isMultiOutput: false)
        let audioHW = MockAudioHardware(devices: [inputDev, outputDev], defaultInputID: 1, defaultOutputID: 2)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true

        let capturedLock = NSLock()
        var captured: [(AUEventSampleTime, UInt8, [UInt8])] = []
        backend.customMIDIScheduleBlock = { sampleTime, cable, length, bytesPtr in
            let bytes = Array(UnsafeBufferPointer(start: bytesPtr, count: length))
            capturedLock.withLock {
                captured.append((sampleTime, cable, bytes))
            }
        }

        let defaults = makeIsolatedDefaults()
        let engine = AudioEngineManager(
            hardware: audioHW,
            backend: backend,
            microphonePermission: MockMicrophonePermission(),
            midiHardware: midiHW,
            userDefaults: defaults,
            stateDirectoryURL: makeStateDirectory()
        )

        var bleOpened = 0
        engine.midiManager.bluetoothWindowPresenter = { bleOpened += 1 }
        engine.midiManager.showBluetoothMIDIWindow()
        XCTAssertEqual(bleOpened, 1)

        engine.activate()
        // Wait for stand-in plugin load
        let loadDeadline = Date().addingTimeInterval(5)
        while engine.activeUnit == nil && Date() < loadDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNotNil(engine.activeUnit)

        // While stopped: MIDI is monitored (amber LED, logged) but NOT forwarded to AU
        midiHW.simulateHardwareMessage(from: pedal, message: .controlChange(channel: 1, controller: 69, value: 2))
        let stopMsgDeadline = Date().addingTimeInterval(2)
        while engine.midiManager.activityModel.lastEvent == nil && Date() < stopMsgDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(engine.midiManager.activityModel.lastEvent?.delivery, .engineStopped)
        XCTAssertEqual(engine.midiManager.activityModel.lastEvent?.sourceName, "Airstep")
        XCTAssertEqual(engine.midiManager.activityModel.activeLEDState, .engineStopped)
        XCTAssertEqual(engine.midiManager.forwardingState, .engineStopped)
        XCTAssertEqual(engine.midiManager.sendNextSnapshotTest(), .engineStopped)
        XCTAssertTrue(capturedLock.withLock { captured.isEmpty })

        // Start audio engine: MIDI now forwards to AU with AUEventSampleTimeImmediate and exact lengths
        engine.startEngine()
        let startDeadline = Date().addingTimeInterval(5)
        while !engine.isRunning && Date() < startDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(engine.isRunning)

        // Badge state follows the attached AU sink (published via a MainActor hop)
        let forwardingDeadline = Date().addingTimeInterval(2)
        while engine.midiManager.forwardingState != .forwarding && Date() < forwardingDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(engine.midiManager.forwardingState, .forwarding)

        // 3-byte CC from hardware + 2-byte PC from virtual port + Test MIDI helpers
        midiHW.simulateHardwareMessage(from: pedal, message: .controlChange(channel: 1, controller: 69, value: 3))
        midiHW.simulateVirtualMessage(.programChange(channel: 2, program: 5))
        XCTAssertEqual(engine.midiManager.sendNextSnapshotTest(channel: 1), .forwarded)
        XCTAssertEqual(engine.midiManager.sendPrevSnapshotTest(channel: 1), .forwarded)

        let capturedSnapshot = capturedLock.withLock { captured }
        XCTAssertEqual(capturedSnapshot.count, 4)
        XCTAssertEqual(capturedSnapshot[0].0, AUEventSampleTimeImmediate)
        XCTAssertEqual(capturedSnapshot[0].1, 0)
        XCTAssertEqual(capturedSnapshot[0].2, [0xB0, 69, 3])
        XCTAssertEqual(capturedSnapshot[1].2, [0xC1, 5])         // 2-byte Program Change!
        XCTAssertEqual(capturedSnapshot[2].2, [0xB0, 69, 8])     // Next Snapshot
        XCTAssertEqual(capturedSnapshot[3].2, [0xB0, 69, 9])     // Prev Snapshot

        // Off mutes virtual port too
        engine.midiManager.selection = .off
        XCTAssertEqual(engine.midiManager.forwardingState, .off)
        midiHW.simulateVirtualMessage(.programChange(channel: 1, program: 1))
        XCTAssertEqual(capturedLock.withLock { captured.count }, 4)

        // Diagnostics includes MIDI state
        let report = engine.buildDiagnosticsReport()
        XCTAssertTrue(report.contains("MIDI Selection: Off"))
        XCTAssertTrue(report.contains("MIDI Virtual Port ('Pluck'): Active"))
        XCTAssertTrue(report.contains("Airstep [uid=777]"))

        // Stop engine detaches sink cleanly
        engine.stopEngineSynchronouslyForTermination()
        XCTAssertEqual(midiHW.stopCount, 1)
    }

    @MainActor
    func testMIDIConcurrentProducersAndSinkTogglingUnderTSan() {
        let pedal = MIDISource(endpointRef: 1, uniqueID: 99, name: "Burst Pedal")
        let hw = MockMIDIHardware(sources: [pedal])
        let midi = MIDIManager(hardware: hw, userDefaults: makeIsolatedDefaults())
        midi.activate()

        let counterLock = NSLock()
        var deliveredCount = 0
        let block: AUScheduleMIDIEventBlock = { _, _, _, _ in
            counterLock.withLock { deliveredCount += 1 }
        }

        let group = DispatchGroup()
        let q1 = DispatchQueue(label: "test.midi.hw", attributes: .concurrent)
        let q2 = DispatchQueue(label: "test.midi.virt", attributes: .concurrent)
        let q3 = DispatchQueue(label: "test.midi.sink", attributes: .concurrent)

        group.enter()
        q1.async {
            for i in 0..<200 {
                hw.simulateHardwareMessage(from: pedal, message: .controlChange(channel: 1, controller: 1, value: UInt8(i % 128)))
            }
            group.leave()
        }

        group.enter()
        q2.async {
            for i in 0..<200 {
                hw.simulateVirtualMessage(.programChange(channel: 1, program: UInt8(i % 128)))
            }
            group.leave()
        }

        group.enter()
        q3.async {
            for i in 0..<50 {
                if i % 2 == 0 {
                    midi.attachAudioUnitSink(block)
                } else {
                    midi.detachAudioUnitSink()
                }
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        let diagnostics = midi.buildDiagnosticsSection()
        XCTAssertTrue(diagnostics.contains("received=400"))
        XCTAssertLessThanOrEqual(midi.activityModel.recentEvents.count, MIDIActivityModel.maxHistoryCount)

        // After the toggling storm, an attached sink delivers exactly one message per send
        midi.attachAudioUnitSink(block)
        let before = counterLock.withLock { deliveredCount }
        hw.simulateHardwareMessage(from: pedal, message: .controlChange(channel: 1, controller: 1, value: 1))
        XCTAssertEqual(counterLock.withLock { deliveredCount }, before + 1)

        midi.stop()
    }

    @MainActor
    func testMIDINoPluginMIDIFallbackWhenAudioUnitHasNoScheduleBlock() {
        let pedal = MIDISource(endpointRef: 21, uniqueID: 888, name: "FootCtrlPlus")
        let midiHW = MockMIDIHardware(sources: [pedal])
        let inputDev = AudioDevice(deviceID: 1, name: "Guitar In", uid: "in-1", inputChannels: 2, outputChannels: 0, sampleRate: 48000, isMultiOutput: false)
        let outputDev = AudioDevice(deviceID: 2, name: "Headphones", uid: "out-1", inputChannels: 0, outputChannels: 2, sampleRate: 48000, isMultiOutput: false)
        let audioHW = MockAudioHardware(devices: [inputDev, outputDev], defaultInputID: 1, defaultOutputID: 2)
        let backend = MockAudioBackend()
        backend.componentAvailable = true
        backend.returnsStandInUnit = true
        backend.customMIDIScheduleBlock = nil

        let engine = AudioEngineManager(
            hardware: audioHW,
            backend: backend,
            microphonePermission: MockMicrophonePermission(),
            midiHardware: midiHW,
            userDefaults: makeIsolatedDefaults(),
            stateDirectoryURL: makeStateDirectory()
        )
        engine.activate()
        let loadDeadline = Date().addingTimeInterval(5)
        while engine.activeUnit == nil && Date() < loadDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }

        engine.startEngine()
        let startDeadline = Date().addingTimeInterval(5)
        while !engine.isRunning && Date() < startDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let stateDeadline = Date().addingTimeInterval(2)
        while engine.midiManager.forwardingState != .noPluginMIDI && Date() < stateDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(engine.midiManager.forwardingState, .noPluginMIDI)
        XCTAssertEqual(engine.midiManager.sendNextSnapshotTest(), .noPluginMIDI)
        XCTAssertEqual(engine.midiManager.activityModel.lastEvent?.delivery, .noPluginMIDI)
        XCTAssertTrue(engine.buildDiagnosticsReport().contains("MIDI Forwarding: No Plugin MIDI Block"))

        engine.stopEngineSynchronouslyForTermination()
    }

    // MARK: - Editor Window Geometry

    private func growthInputs(
        window: NSRect,
        visible: NSSize,
        belowTitleBar: CGFloat,
        minimum: NSSize,
        screen: NSRect? = NSRect(x: 0, y: 25, width: 1920, height: 1055),
        isFullScreen: Bool = false
    ) -> EditorWindowGrowthInputs {
        EditorWindowGrowthInputs(
            windowFrame: window,
            visibleSize: visible,
            heightBelowTitleBar: belowTitleBar,
            minimumSize: minimum,
            screenVisibleFrame: screen,
            isFullScreen: isFullScreen
        )
    }

    func testWindowGrowthCoversTheLoggedHeightShortfallsInOneStep() {
        // Helix Native: a 440 pt window with 400 pt below the title bar, 412.5 pt visible, 425 pt needed
        let native = growthInputs(
            window: NSRect(x: 100, y: 300, width: 1245, height: 440),
            visible: NSSize(width: 954, height: 412.5),
            belowTitleBar: 400,
            minimum: NSSize(width: 954, height: 425)
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(native), NSRect(x: 100, y: 275, width: 1245, height: 465))

        // Helix Stadium Native: a 600 pt window with 560 pt below the title bar, 580 pt visible, 600 pt needed
        let stadium = growthInputs(
            window: NSRect(x: 100, y: 300, width: 1144, height: 600),
            visible: NSSize(width: 853, height: 580),
            belowTitleBar: 560,
            minimum: NSSize(width: 853, height: 600)
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(stadium), NSRect(x: 100, y: 260, width: 1144, height: 640))

        var fits = stadium
        fits.windowFrame = NSRect(x: 100, y: 260, width: 1144, height: 640)
        fits.visibleSize = NSSize(width: 853, height: 600)
        fits.heightBelowTitleBar = 600
        XCTAssertNil(EditorWindowGeometry.frameGrownToFitMinimum(fits))

        var fullScreen = stadium
        fullScreen.isFullScreen = true
        XCTAssertNil(EditorWindowGeometry.frameGrownToFitMinimum(fullScreen))
    }

    func testWindowGrowthStaysWithinAScreenThatDoesNotStartAtTheOrigin() {
        // A display to the left of the main one, raised by 180 pt
        let screen = NSRect(x: -1728, y: 180, width: 1728, height: 1050)

        // Growing down would leave the screen, so the window moves up instead
        let low = growthInputs(
            window: NSRect(x: -1200, y: 200, width: 1144, height: 600),
            visible: NSSize(width: 853, height: 560),
            belowTitleBar: 560,
            minimum: NSSize(width: 853, height: 600),
            screen: screen
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(low), NSRect(x: -1200, y: 180, width: 1144, height: 640))

        // Growing right would leave the screen, so the window moves left instead
        let narrow = growthInputs(
            window: NSRect(x: -900, y: 400, width: 800, height: 700),
            visible: NSSize(width: 800, height: 660),
            belowTitleBar: 660,
            minimum: NSSize(width: 999.5, height: 600),
            screen: screen
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(narrow), NSRect(x: -1000, y: 400, width: 1000, height: 700))
    }

    func testWindowGrowthOnAConstrainedScreenNeverShrinksOrMovesTheWindow() {
        let shortfall = (visible: NSSize(width: 853, height: 560), minimum: NSSize(width: 853, height: 600))

        // Only 20 of the missing 40 pt fit on the screen
        let partial = growthInputs(
            window: NSRect(x: 0, y: 0, width: 1144, height: 600),
            visible: shortfall.visible,
            belowTitleBar: 560,
            minimum: shortfall.minimum,
            screen: NSRect(x: 0, y: 0, width: 1440, height: 620)
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(partial), NSRect(x: 0, y: 0, width: 1144, height: 620))

        // No room at all: the window stays where it is, even though part of it is off the screen
        let full = growthInputs(
            window: NSRect(x: 500, y: -100, width: 1144, height: 600),
            visible: shortfall.visible,
            belowTitleBar: 560,
            minimum: shortfall.minimum,
            screen: NSRect(x: 0, y: 0, width: 1440, height: 600)
        )
        XCTAssertNil(EditorWindowGeometry.frameGrownToFitMinimum(full))

        // Wider than the screen already: the height grows, the width and x are left alone
        let wide = growthInputs(
            window: NSRect(x: 0, y: 100, width: 1144, height: 600),
            visible: shortfall.visible,
            belowTitleBar: 560,
            minimum: shortfall.minimum,
            screen: NSRect(x: 0, y: 0, width: 1024, height: 768)
        )
        XCTAssertEqual(EditorWindowGeometry.frameGrownToFitMinimum(wide), NSRect(x: 0, y: 60, width: 1144, height: 640))
    }

    func testFirstLaunchFitCountsTheTitleBarAndClampsToTheScreenButNotBelowTheMinimum() {
        // Helix Native beside the sidebar: the area below a 40 pt title bar becomes 1325 x 656
        XCTAssertEqual(
            EditorWindowGeometry.frameFittedToPlugin(
                windowFrame: NSRect(x: 200, y: 100, width: 1580, height: 800),
                contentLayoutSize: NSSize(width: 1580, height: 760),
                nativeSize: NSSize(width: 1034, height: 656),
                minimumEditorSize: NSSize(width: 954, height: 425),
                sidebarWidth: 291,
                screenVisibleFrame: NSRect(x: 0, y: 25, width: 1920, height: 1055)
            ),
            NSRect(x: 200, y: 204, width: 1325, height: 696)
        )

        // Already there, within 2 pt
        XCTAssertNil(
            EditorWindowGeometry.frameFittedToPlugin(
                windowFrame: NSRect(x: 200, y: 204, width: 1326, height: 696),
                contentLayoutSize: NSSize(width: 1326, height: 656),
                nativeSize: NSSize(width: 1034, height: 656),
                minimumEditorSize: NSSize(width: 954, height: 425),
                sidebarWidth: 291,
                screenVisibleFrame: NSRect(x: 0, y: 25, width: 1920, height: 1055)
            )
        )

        // Helix Stadium Native on a 1440 pt laptop: clamped to the screen's width
        XCTAssertEqual(
            EditorWindowGeometry.frameFittedToPlugin(
                windowFrame: NSRect(x: 0, y: 75, width: 1440, height: 800),
                contentLayoutSize: NSSize(width: 1440, height: 760),
                nativeSize: NSSize(width: 1280, height: 720),
                minimumEditorSize: NSSize(width: 853, height: 600),
                sidebarWidth: 291,
                screenVisibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
            ),
            NSRect(x: 0, y: 115, width: 1440, height: 760)
        )

        // A screen smaller than the minimum: the minimum wins, with and without the sidebar
        let smallScreen = NSRect(x: 0, y: 0, width: 1024, height: 640)
        for (sidebarWidth, expectedWidth) in [(CGFloat(291), CGFloat(1144)), (0, 1024)] {
            XCTAssertEqual(
                EditorWindowGeometry.frameFittedToPlugin(
                    windowFrame: NSRect(x: 0, y: 0, width: 900, height: 500),
                    contentLayoutSize: NSSize(width: 900, height: 460),
                    nativeSize: NSSize(width: 1280, height: 720),
                    minimumEditorSize: NSSize(width: 853, height: 600),
                    sidebarWidth: sidebarWidth,
                    screenVisibleFrame: smallScreen
                ),
                NSRect(x: 0, y: 0, width: expectedWidth, height: 640)
            )
        }
    }

    // MARK: - Editor Window Growth Scheduling

    private static let stadiumMinimum = NSSize(width: 853, height: 600)
    private static let shortContent = NSSize(width: 853, height: 560)

    @MainActor
    func testLayoutPassesScheduleOneWindowGrowthThatCoversTheShortfall() {
        let rig = EditorGrowthRig(contentSize: Self.shortContent)
        rig.scrollView.minimumDocumentSize = Self.stadiumMinimum
        rig.scrollView.tile()
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 1)

        let before = rig.window.frame
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame.height, before.height + 40)
        XCTAssertEqual(rig.window.frame.maxY, before.maxY)
        XCTAssertEqual(rig.window.frame.width, before.width)

        // The editor fits now, so later layout passes have nothing to schedule
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 1)
    }

    @MainActor
    func testWindowGrowthIsSkippedWhenTheShortfallIsGoneBeforeItFires() {
        let rig = EditorGrowthRig(contentSize: Self.shortContent)
        rig.scrollView.minimumDocumentSize = Self.stadiumMinimum
        XCTAssertEqual(rig.scheduledCount, 1)

        rig.window.setContentSize(NSSize(width: 900, height: 650))
        let resized = rig.window.frame
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame, resized)
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 1)
    }

    @MainActor
    func testShortfallTheScreenCannotFitIsAttemptedOncePerGeometryAndStillScrolls() throws {
        let rig = EditorGrowthRig(contentSize: Self.shortContent)
        let original = rig.window.frame
        rig.screen = original
        rig.scrollView.minimumDocumentSize = Self.stadiumMinimum
        XCTAssertEqual(rig.scheduledCount, 1)

        // No room to grow: nothing changes, and repeated layout passes do not try again
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame, original)
        for _ in 0..<5 {
            rig.scrollView.tile()
        }
        XCTAssertEqual(rig.scheduledCount, 1)

        // The editor keeps its minimum size and scrolls inside the smaller viewport
        let document = try XCTUnwrap(rig.scrollView.documentView)
        XCTAssertEqual(document.frame.size, Self.stadiumMinimum)
        XCTAssertEqual(rig.scrollView.documentVisibleRect.height, 560)

        // The screen gains 10 pt: one more attempt grows by what fits, then stops again
        rig.screen = NSRect(x: original.minX, y: original.minY - 10, width: original.width, height: original.height + 10)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        XCTAssertEqual(rig.scheduledCount, 2)
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame.height, original.height + 10)
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 3)
        rig.fireScheduled()
        for _ in 0..<5 {
            rig.scrollView.tile()
        }
        XCTAssertEqual(rig.scheduledCount, 3)
        XCTAssertEqual(rig.window.frame.height, original.height + 10)

        // Moved to a larger display: the rest of the shortfall is covered
        rig.screen = NSRect(x: 0, y: 0, width: 4000, height: 3000)
        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: rig.window)
        XCTAssertEqual(rig.scheduledCount, 4)
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame.height, original.height + 40)
        XCTAssertEqual(rig.window.frame.maxY, original.maxY)
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 4)
    }

    @MainActor
    func testWindowGrowthWaitsForALiveResizeToEnd() {
        let rig = EditorGrowthRig(contentSize: Self.shortContent)
        let original = rig.window.frame
        rig.scrollView.minimumDocumentSize = Self.stadiumMinimum
        XCTAssertEqual(rig.scheduledCount, 1)

        // The delay elapses mid-drag: the window is left to the user
        rig.window.simulatesLiveResize = true
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame, original)
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 1)

        rig.window.simulatesLiveResize = false
        rig.scrollView.viewDidEndLiveResize()
        XCTAssertEqual(rig.scheduledCount, 2)
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame.height, original.height + 40)
    }

    @MainActor
    func testWindowGrowthIsScheduledWhenTheEditorJoinsAWindow() {
        let rig = EditorGrowthRig(contentSize: Self.shortContent, attached: false)
        rig.scrollView.minimumDocumentSize = Self.stadiumMinimum
        rig.scrollView.tile()
        XCTAssertEqual(rig.scheduledCount, 0)

        let original = rig.window.frame
        rig.attach()
        XCTAssertEqual(rig.scheduledCount, 1)
        rig.fireScheduled()
        XCTAssertEqual(rig.window.frame.height, original.height + 40)
    }

    // MARK: - Editor Window Fit

    @MainActor
    private func makeFitter(savedFrameNames: Set<String>) -> EditorWindowFitter {
        makeFitter(policy: EditorWindowFitPolicy(savedFrameNames: savedFrameNames))
    }

    @MainActor
    private func makeFitter(policy: EditorWindowFitPolicy) -> EditorWindowFitter {
        let fitter = EditorWindowFitter(policy: policy)
        fitter.minimumEditorSize = NSSize(width: 954, height: 425)
        fitter.sidebarWidth = 291
        fitter.animatesFit = false
        fitter.screenVisibleFrame = { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) }
        return fitter
    }

    @MainActor
    func testFirstLaunchWindowIsFittedOnceWhicheverOfLoadAndAttachmentComesLast() {
        let idealSize = NSSize(width: 1580, height: 760)
        let nativeSize = NSSize(width: 1034, height: 656)

        for editorLoadsBeforeAttachment in [true, false] {
            let window = TestEditorWindow.make(contentSize: idealSize)
            window.simulatedAutosaveName = "Main Window"
            let fitter = makeFitter(savedFrameNames: ["Another Window"])
            let top = window.frame.maxY

            if editorLoadsBeforeAttachment {
                fitter.editorDidLoad(nativeSize: nativeSize)
                XCTAssertEqual(window.contentLayoutRect.size, idealSize)
                // The sidebar was hidden while the editor waited for its window
                fitter.sidebarWidth = 0
                fitter.containerDidMove(to: window)
                XCTAssertEqual(window.contentLayoutRect.size, nativeSize)
            } else {
                fitter.containerDidMove(to: window)
                XCTAssertEqual(window.contentLayoutRect.size, idealSize)
                fitter.editorDidLoad(nativeSize: nativeSize)
                XCTAssertEqual(window.contentLayoutRect.size, NSSize(width: 1325, height: 656))
            }
            XCTAssertEqual(window.frame.maxY, top)

            // A reload later in the same launch keeps the size the user chose since
            let userSize = NSSize(width: 1500, height: 700)
            window.setContentSize(userSize)
            fitter.editorWillLoad()
            fitter.editorDidLoad(nativeSize: nativeSize)
            fitter.containerDidMove(to: window)
            XCTAssertEqual(window.contentLayoutRect.size, userSize)
        }
    }

    @MainActor
    func testEditorLoadedAfterItsContainerLeftTheWindowDoesNotFitThatWindow() {
        let idealSize = NSSize(width: 1580, height: 760)
        let nativeSize = NSSize(width: 1034, height: 656)
        let window = TestEditorWindow.make(contentSize: idealSize)
        let policy = EditorWindowFitPolicy(savedFrameNames: [])

        let fitter = makeFitter(policy: policy)
        let container = EditorContainerView(frame: NSRect(origin: .zero, size: idealSize))
        container.onMoveToWindow = { fitter.containerDidMove(to: $0) }
        window.contentView?.addSubview(container)
        fitter.editorWillLoad()

        // The container leaves the window before the plugin has built its editor
        container.removeFromSuperview()
        fitter.editorDidLoad(nativeSize: nativeSize)
        XCTAssertEqual(window.contentLayoutRect.size, idealSize)

        // The launch's one fit goes to the editor that is shown next
        let nextFitter = makeFitter(policy: policy)
        let nextContainer = EditorContainerView(frame: NSRect(origin: .zero, size: idealSize))
        nextContainer.onMoveToWindow = { nextFitter.containerDidMove(to: $0) }
        window.contentView?.addSubview(nextContainer)
        nextFitter.editorDidLoad(nativeSize: nativeSize)
        XCTAssertEqual(window.contentLayoutRect.size, NSSize(width: 1325, height: 656))
    }

    @MainActor
    func testEditorAnsweredAfterItsHostWasRemovedLeavesTheWindowAndTheFitAlone() async throws {
        let idealSize = NSSize(width: 1580, height: 760)
        let audioUnit = try await DeferredEditorAudioUnit.instantiate()
        let fitPolicy = EditorWindowFitPolicy(savedFrameNames: [])
        let model = EditorHostModel()
        let window = TestEditorWindow.make(contentSize: idealSize)
        let host = NSHostingView(rootView: EditorHostView(model: model, audioUnit: audioUnit, fitPolicy: fitPolicy))
        host.frame = NSRect(origin: .zero, size: idealSize)
        host.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(host)
        await waitUntil { DeferredEditorAudioUnit.pendingEditorRequestCount == 1 }

        func hostedViews(under view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + hostedViews(under: $0) }
        }
        let container = try XCTUnwrap(hostedViews(under: host).first { $0 is EditorContainerView })
        XCTAssertTrue(container.window === window)

        // SwiftUI takes the editor away while the plugin is still building its view
        model.showsEditor = false
        await waitUntil { container.window == nil }
        let editor = NSViewController()
        editor.view = NSView(frame: NSRect(x: 0, y: 0, width: 1034, height: 656))
        editor.preferredContentSize = NSSize(width: 1034, height: 656)
        DeferredEditorAudioUnit.answerEditorRequest(with: editor)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(window.contentLayoutRect.size, idealSize)
        XCTAssertTrue(container.subviews.isEmpty)
        XCTAssertTrue(fitPolicy.claimFit(for: window), "The launch's one fit is still there for an editor that is shown.")
    }

    @MainActor
    func testRestoredWindowKeepsItsSizeWhenTheEditorLoads() {
        let restoredSize = NSSize(width: 1300, height: 500)

        for editorLoadsBeforeAttachment in [true, false] {
            let window = TestEditorWindow.make(contentSize: restoredSize)
            window.simulatedAutosaveName = "Main Window"
            let fitter = makeFitter(savedFrameNames: ["Main Window"])

            if editorLoadsBeforeAttachment {
                fitter.editorDidLoad(nativeSize: NSSize(width: 1034, height: 656))
                fitter.containerDidMove(to: window)
            } else {
                fitter.containerDidMove(to: window)
                fitter.editorDidLoad(nativeSize: NSSize(width: 1034, height: 656))
            }
            XCTAssertEqual(window.contentLayoutRect.size, restoredSize)
        }
    }

    @MainActor
    func testSavedWindowFrameNamesAreReadFromDefaults() throws {
        let defaults = try makeSuiteDefaults()
        XCTAssertFalse(EditorWindowFitPolicy.savedFrameNames(in: defaults).contains("PluckTests Main Window"))

        defaults.set("200 200 1580 800 0 0 1920 1080 " as Any, forKey: "NSWindow Frame PluckTests Main Window")
        XCTAssertTrue(EditorWindowFitPolicy.savedFrameNames(in: defaults).contains("PluckTests Main Window"))
    }

    // MARK: - Opt-in Real Hardware Tests

    func testCoreAudioDeviceFetching() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PLUCK_RUN_HARDWARE_TESTS"] == "1",
            "Set PLUCK_RUN_HARDWARE_TESTS=1 to run live CoreAudio hardware tests."
        )
        let devices = CoreAudioHelper.getAllDevices()
        XCTAssertFalse(devices.isEmpty)
        for dev in devices {
            XCTAssertFalse(dev.name.isEmpty)
            XCTAssertFalse(dev.uid.isEmpty)
        }
    }
}
