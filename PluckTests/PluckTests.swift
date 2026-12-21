import XCTest
import AVFoundation
import CoreAudio
@testable import Pluck

// MARK: - Test Mocks

private final class MockAudioHardware: AudioHardwareProviding, @unchecked Sendable {
    private let lock = NSLock()
    var devices: [AudioDevice]
    var defaultInputID: AudioDeviceID?
    var defaultOutputID: AudioDeviceID?
    var bufferSizes: [AudioDeviceID: UInt32] = [:]
    var sampleRates: [AudioDeviceID: Double] = [:]
    var destroyedOrphansCount = 0
    var createdAggregateID: AudioDeviceID = 9000
    var listenerQueue: DispatchQueue?
    var listenerBlock: (@Sendable () -> Void)?

    init(devices: [AudioDevice], defaultInputID: AudioDeviceID? = nil, defaultOutputID: AudioDeviceID? = nil) {
        self.devices = devices
        self.defaultInputID = defaultInputID
        self.defaultOutputID = defaultOutputID
    }

    func destroyAllOrphanedAggregateDevices() {
        lock.lock()
        destroyedOrphansCount += 1
        lock.unlock()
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
        bufferSizes[deviceID] = size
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
    private var _componentAvailable = false
    private var _configureCount = 0
    private var _stopCount = 0
    private var _isRunning = false
    private var _shouldThrowOnStart = false
    private var _isConfiguring = false
    private var _configureGate: DispatchSemaphore? = nil

    var activeEngineID: ObjectIdentifier? {
        get { lock.withLock { _activeEngineID } }
        set { lock.withLock { _activeEngineID = newValue } }
    }

    var componentAvailable: Bool {
        get { lock.withLock { _componentAvailable } }
        set { lock.withLock { _componentAvailable = newValue } }
    }

    var configureCount: Int {
        lock.withLock { _configureCount }
    }

    var stopCount: Int {
        lock.withLock { _stopCount }
    }

    var isRunning: Bool {
        lock.withLock { _isRunning }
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

    func isComponentAvailable(_ desc: AudioComponentDescription) -> Bool {
        lock.withLock { _componentAvailable }
    }

    func instantiateAudioUnit(_ desc: AudioComponentDescription, completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void) {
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
            if _shouldThrowOnStart {
                throw NSError(domain: "MockAudioBackend", code: -2, userInfo: [NSLocalizedDescriptionKey: "Simulated start error"])
            }
            _isRunning = shouldStart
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

private struct MockMicrophonePermission: MicrophonePermissionProviding {
    func authorizationStatus() -> AVAuthorizationStatus { .authorized }

    func requestAccess(completion: @escaping @Sendable (Bool) -> Void) { completion(true) }
}

// MARK: - Test Suite

final class PluckTests: XCTestCase {

    private func makeIsolatedDefaults() -> UserDefaults {
        MockUserDefaults()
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

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults)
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
        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults)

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

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults)
        manager.selectedInputChannel = 1 // Channel 2
        XCTAssertEqual(manager.selectedInputChannel, 1)

        // Switching to a 1-channel device must clamp inputChannel to 0 without firing nested didSet storms
        manager.selectedInputDevice = oneCh
        XCTAssertEqual(manager.selectedInputChannel, 0)
    }

    @MainActor
    func testStopDuringStartRaceRegression() async {
        let dev = AudioDevice(deviceID: 10, name: "Interface", uid: "if-uid", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let hardware = MockAudioHardware(devices: [dev], defaultInputID: 10, defaultOutputID: 10)
        let backend = MockAudioBackend()
        let configureGate = DispatchSemaphore(value: 0)
        backend.configureGate = configureGate
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: defaults)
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
    func testUSBDisconnectStopsEngineInsteadOfBuiltInMic() async {
        let usb = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let headphones = AudioDevice(deviceID: 12, name: "External Headphones", uid: "hp-uid", inputChannels: 0, outputChannels: 2, sampleRate: 48000)

        let hardware = MockAudioHardware(devices: [usb, builtInMic, headphones], defaultInputID: 10, defaultOutputID: 12)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, microphonePermission: MockMicrophonePermission(), userDefaults: defaults)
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
    func testBuiltInMicAndSpeakersFlagFeedbackRisk() {
        let usb = AudioDevice(deviceID: 10, name: "Scarlett 2i2", uid: "usb-scarlett", inputChannels: 2, outputChannels: 2, sampleRate: 48000)
        let builtInMic = AudioDevice(deviceID: 11, name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", inputChannels: 1, outputChannels: 0, sampleRate: 48000)
        let headphones = AudioDevice(deviceID: 12, name: "External Headphones", uid: "hp-uid", inputChannels: 0, outputChannels: 2, sampleRate: 48000)

        let hardware = MockAudioHardware(devices: [usb, builtInMic, headphones], defaultInputID: 10, defaultOutputID: 12)
        let backend = MockAudioBackend()
        let defaults = makeIsolatedDefaults()

        let manager = AudioEngineManager(hardware: hardware, backend: backend, userDefaults: defaults)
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
