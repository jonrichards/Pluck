import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Accelerate
import os

/// Strongly typed lifecycle state for `AudioEngineManager`.
public enum EngineState: Equatable, Sendable {
    case idle
    case loadingPlugin
    case ready
    case starting
    case running
    case error(String)

    public var statusText: String {
        switch self {
        case .idle:
            return "Ready. Select devices and Start Engine."
        case .loadingPlugin:
            return "Loading Helix Native..."
        case .ready:
            return "Helix Native loaded."
        case .starting:
            return "Starting Audio Engine..."
        case .running:
            return "Engine active."
        case .error(let message):
            return message
        }
    }

    public var isError: Bool {
        if case .error = self { return true }
        return false
    }
}

/// Abstraction over CoreAudio HAL operations for hermetic unit testing.
public protocol AudioHardwareProviding: Sendable {
    func destroyAllOrphanedAggregateDevices()
    func getAllDevices() -> [AudioDevice]
    func getDefaultDeviceID(isInput: Bool) -> AudioDeviceID?
    func getBufferSize(deviceID: AudioDeviceID) -> UInt32
    func setBufferSize(deviceID: AudioDeviceID, size: UInt32) -> Bool
    func getNominalSampleRate(deviceID: AudioDeviceID) -> Double
    func setNominalSampleRate(deviceID: AudioDeviceID, sampleRate: Double) -> Bool
    func getChannelCount(deviceID: AudioDeviceID, isInput: Bool) -> Int
    func getSubDeviceUIDs(for multiOutputDeviceID: AudioDeviceID) -> [String]
    func getDeviceID(for uid: String) -> AudioDeviceID?
    func createMultiOutputAggregate(for multiOutputDeviceID: AudioDeviceID) -> AudioDeviceID?
    @discardableResult func destroyAggregateDevice(_ deviceID: AudioDeviceID) -> Bool
    func getDeviceLatencyFrames(deviceID: AudioDeviceID, isInput: Bool) -> UInt32
    func addDevicesListener(queue: DispatchQueue, block: @escaping @Sendable () -> Void) -> DeviceListenerToken?
}

/// Live CoreAudio HAL implementation backed by `CoreAudioHelper`.
public struct SystemAudioHardware: AudioHardwareProviding {
    public init() {}

    public func destroyAllOrphanedAggregateDevices() {
        CoreAudioHelper.destroyAllOrphanedAggregateDevices()
    }

    public func getAllDevices() -> [AudioDevice] {
        CoreAudioHelper.getAllDevices()
    }

    public func getDefaultDeviceID(isInput: Bool) -> AudioDeviceID? {
        CoreAudioHelper.getDefaultDeviceID(isInput: isInput)
    }

    public func getBufferSize(deviceID: AudioDeviceID) -> UInt32 {
        CoreAudioHelper.getBufferSize(deviceID: deviceID)
    }

    public func setBufferSize(deviceID: AudioDeviceID, size: UInt32) -> Bool {
        CoreAudioHelper.setBufferSize(deviceID: deviceID, size: size)
    }

    public func getNominalSampleRate(deviceID: AudioDeviceID) -> Double {
        CoreAudioHelper.getNominalSampleRate(deviceID: deviceID)
    }

    public func setNominalSampleRate(deviceID: AudioDeviceID, sampleRate: Double) -> Bool {
        CoreAudioHelper.setNominalSampleRate(deviceID: deviceID, sampleRate: sampleRate)
    }

    public func getChannelCount(deviceID: AudioDeviceID, isInput: Bool) -> Int {
        CoreAudioHelper.getChannelCount(deviceID: deviceID, isInput: isInput)
    }

    public func getSubDeviceUIDs(for multiOutputDeviceID: AudioDeviceID) -> [String] {
        CoreAudioHelper.getSubDeviceUIDs(for: multiOutputDeviceID)
    }

    public func getDeviceID(for uid: String) -> AudioDeviceID? {
        CoreAudioHelper.getDeviceID(for: uid)
    }

    public func createMultiOutputAggregate(for multiOutputDeviceID: AudioDeviceID) -> AudioDeviceID? {
        CoreAudioHelper.createMultiOutputAggregate(for: multiOutputDeviceID)
    }

    @discardableResult
    public func destroyAggregateDevice(_ deviceID: AudioDeviceID) -> Bool {
        CoreAudioHelper.destroyAggregateDevice(deviceID)
    }

    public func getDeviceLatencyFrames(deviceID: AudioDeviceID, isInput: Bool) -> UInt32 {
        CoreAudioHelper.getDeviceLatencyFrames(deviceID: deviceID, isInput: isInput)
    }

    public func addDevicesListener(queue: DispatchQueue, block: @escaping @Sendable () -> Void) -> DeviceListenerToken? {
        CoreAudioHelper.addDevicesListener(queue: queue, block: block)
    }
}

/// Abstraction over microphone permission for hermetic unit testing.
protocol MicrophonePermissionProviding: Sendable {
    func authorizationStatus() -> AVAuthorizationStatus
    func requestAccess(completion: @escaping @Sendable (Bool) -> Void)
}

/// Live microphone permission backed by `AVCaptureDevice`.
struct SystemMicrophonePermission: MicrophonePermissionProviding {
    func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func requestAccess(completion: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: completion)
    }
}

/// Abstraction over `AVAudioEngine` + `AudioInputCapturer` graph lifecycle for deterministic testing.
protocol AudioBackendControlling: AnyObject, Sendable {
    var activeEngineID: ObjectIdentifier? { get }
    func isComponentAvailable(_ desc: AudioComponentDescription) -> Bool
    func instantiateAudioUnit(_ desc: AudioComponentDescription, completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void)
    func preparePassively(audioUnit: AVAudioUnit, ringBuffer: AudioRingBuffer)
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
    ) throws
    func stopAll()
}

/// Production audio backend driving `AVAudioEngine` and `AudioInputCapturer`.
/// Must only be accessed from `AudioQueueWorker.audioQueue`.
final class LiveAudioBackend: AudioBackendControlling, @unchecked Sendable {
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var inputCapturer: AudioInputCapturer?

    var activeEngineID: ObjectIdentifier? { ObjectIdentifier(engine) }

    func isComponentAvailable(_ desc: AudioComponentDescription) -> Bool {
        var mutableDesc = desc
        return AudioComponentFindNext(nil, &mutableDesc) != nil
    }

    func instantiateAudioUnit(_ desc: AudioComponentDescription, completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void) {
        AVAudioUnit.instantiate(with: desc, options: [], completionHandler: completion)
    }

    func preparePassively(audioUnit: AVAudioUnit, ringBuffer: AudioRingBuffer) {
        stopAll()
        let newEngine = AVAudioEngine()
        self.engine = newEngine

        let hardwareFormat = newEngine.outputNode.outputFormat(forBus: 0)
        let sampleRate = hardwareFormat.sampleRate > 0 ? hardwareFormat.sampleRate : 48000.0
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let stereoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false) else {
            return
        }

        if let oldEngine = audioUnit.engine, oldEngine !== newEngine {
            oldEngine.detach(audioUnit)
        }
        if audioUnit.engine !== newEngine {
            newEngine.attach(audioUnit)
        }

        let ringPtr = Unmanaged.passUnretained(ringBuffer)
        let srcNode = AVAudioSourceNode(format: monoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let rb = ringPtr.takeUnretainedValue()
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            if let buffer = abl.first, let ptr = buffer.mData?.assumingMemoryBound(to: Float.self) {
                rb.read(into: ptr, count: Int(frameCount))
            }
            return noErr
        }
        self.sourceNode = srcNode
        newEngine.attach(srcNode)
        newEngine.connect(srcNode, to: audioUnit, format: monoFormat)
        newEngine.connect(audioUnit, to: newEngine.mainMixerNode, format: stereoFormat)
        newEngine.connect(newEngine.mainMixerNode, to: newEngine.outputNode, format: stereoFormat)
        newEngine.prepare()
    }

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
        stopAll()

        guard let au = audioUnit else {
            throw NSError(domain: "LiveAudioBackend", code: -1, userInfo: [NSLocalizedDescriptionKey: "Helix Native Audio Unit is not loaded."])
        }

        let newEngine = AVAudioEngine()
        self.engine = newEngine

        let prefill = AudioRingBuffer.targetLatencyFrames(for: bufferSize)
        ringBuffer.setTargetBufferSize(bufferSize)
        ringBuffer.reset(prefillFrames: prefill)

        if let outputUnit = newEngine.outputNode.audioUnit {
            var deviceID = targetOutputDeviceID
            let deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            let devStatus = AudioUnitSetProperty(
                outputUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                deviceSize
            )
            guard devStatus == noErr else {
                throw NSError(domain: "LiveAudioBackend", code: Int(devStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to bind output device (\(devStatus))."])
            }

            if totalOutputChannels > 0 {
                var channelMap = CoreAudioHelper.createOutputChannelMap(
                    totalChannels: totalOutputChannels,
                    subDeviceChannelCounts: subDeviceChannelCounts
                )
                let mapSize = UInt32(MemoryLayout<Int32>.size * channelMap.count)
                _ = AudioUnitSetProperty(outputUnit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 0, &channelMap, mapSize)
            }
        }

        let capturer = try AudioInputCapturer(
            deviceID: inputDeviceID,
            inputChannel: inputChannel,
            captureSampleRate: captureSampleRate,
            targetSampleRate: targetSampleRate,
            bufferSize: bufferSize,
            ringBuffer: ringBuffer
        )
        self.inputCapturer = capturer

        if let oldEngine = au.engine, oldEngine !== newEngine {
            oldEngine.detach(au)
        }
        if au.engine !== newEngine {
            newEngine.attach(au)
        }

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ),
        let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "LiveAudioBackend", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to create PCM audio formats."])
        }

        // Unmanaged pointer is safe because stopAll() always stops the engine before ringBuffer can reset or deallocate.
        let ringPtr = Unmanaged.passUnretained(ringBuffer)
        let srcNode = AVAudioSourceNode(format: monoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let rb = ringPtr.takeUnretainedValue()
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            if let buffer = abl.first, let ptr = buffer.mData?.assumingMemoryBound(to: Float.self) {
                rb.read(into: ptr, count: Int(frameCount))
            }
            return noErr
        }
        self.sourceNode = srcNode
        newEngine.attach(srcNode)

        newEngine.connect(srcNode, to: au, format: monoFormat)
        newEngine.connect(au, to: newEngine.mainMixerNode, format: stereoFormat)
        newEngine.connect(newEngine.mainMixerNode, to: newEngine.outputNode, format: stereoFormat)

        newEngine.mainMixerNode.removeTap(onBus: 0)
        newEngine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            let rb = ringPtr.takeUnretainedValue()
            let (rms, peak) = Self.calculateMetrics(buffer: buffer)
            rb.recordOutputMetrics(rms: rms, peak: peak)
        }

        newEngine.prepare()

        if let outputUnit = newEngine.outputNode.audioUnit, totalOutputChannels > 0 {
            var channelMap = CoreAudioHelper.createOutputChannelMap(
                totalChannels: totalOutputChannels,
                subDeviceChannelCounts: subDeviceChannelCounts
            )
            let mapSize = UInt32(MemoryLayout<Int32>.size * channelMap.count)
            _ = AudioUnitSetProperty(outputUnit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 0, &channelMap, mapSize)
            _ = AudioUnitSetProperty(outputUnit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Global, 0, &channelMap, mapSize)
        }

        if shouldStart {
            try capturer.start()
            do {
                try newEngine.start()
            } catch {
                capturer.stop()
                throw error
            }
        }
    }

    func stopAll() {
        inputCapturer?.stop()
        inputCapturer = nil
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
        sourceNode = nil
    }

    private static func calculateMetrics(buffer: AVAudioPCMBuffer) -> (rms: Float, peak: Float) {
        guard let channelData = buffer.floatChannelData else { return (0.0, 0.0) }
        let channelCount = Int(buffer.format.channelCount)
        let frameLength = Int(buffer.frameLength)
        guard channelCount > 0, frameLength > 0 else { return (0.0, 0.0) }

        var maxRMS: Float = 0.0
        var maxPeak: Float = 0.0
        for ch in 0..<channelCount {
            var rms: Float = 0.0
            var peak: Float = 0.0
            vDSP_rmsqv(channelData[ch], 1, &rms, vDSP_Length(frameLength))
            vDSP_maxmgv(channelData[ch], 1, &peak, vDSP_Length(frameLength))
            if rms > maxRMS { maxRMS = rms }
            if peak > maxPeak { maxPeak = peak }
        }
        return (maxRMS, maxPeak)
    }
}

private struct RoutingSnapshot: Sendable {
    let input: AudioDevice?
    let output: AudioDevice?
    let inputChannel: Int
    let bufferSize: UInt32
    let isBypassed: Bool
}

/// Carries a value across a concurrency boundary that the compiler cannot verify.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

/// Serializes all hardware, CoreAudio aggregate, and `AVAudioEngine` mutations onto `audioQueue`.
private final class AudioQueueWorker: @unchecked Sendable {
    let audioQueue = DispatchQueue(label: "pl.tepper.pluck.audioQueue", qos: .userInitiated)
    private let hardware: AudioHardwareProviding
    private let backend: AudioBackendControlling
    private let ringBuffer: AudioRingBuffer
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "AudioEngine")

    private var configVersion: Int = 0
    private var desiredRunning: Bool = false
    private var privateAggregateID: AudioDeviceID? = nil
    private var helixUnit: AVAudioUnit? = nil
    private weak var owner: AudioEngineManager?

    init(
        owner: AudioEngineManager,
        hardware: AudioHardwareProviding,
        backend: AudioBackendControlling,
        ringBuffer: AudioRingBuffer
    ) {
        self.owner = owner
        self.hardware = hardware
        self.backend = backend
        self.ringBuffer = ringBuffer
    }

    func activeEngineMatches(_ engineID: ObjectIdentifier?) -> Bool {
        guard let engineID = engineID else { return true }
        return engineID == backend.activeEngineID
    }

    func activatePassively() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.hardware.destroyAllOrphanedAggregateDevices()
            self.loadHelixUnitIfNeeded { _ in }
        }
    }

    func start(version: Int, snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.configVersion = version
            self.desiredRunning = true
            self.configureAndRun(version: version, snapshot: snapshot)
        }
    }

    func reconfigureIfRunning(version: Int, snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self, self.desiredRunning else { return }
            self.configVersion = version
            self.configureAndRun(version: version, snapshot: snapshot)
        }
    }

    func applyBufferSizeIfRunning(snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self, self.desiredRunning else { return }
            self.applyHardwareBufferSize(snapshot: snapshot, targetOutputDeviceID: self.privateAggregateID ?? snapshot.output?.deviceID)
        }
    }

    func stop(version: Int) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.configVersion = version
            self.desiredRunning = false
            self.teardownHardware()
        }
    }

    func stopSynchronously() {
        audioQueue.sync {
            self.configVersion += 1
            self.desiredRunning = false
            self.teardownHardware()
        }
    }

    func handleTopologyChanged() {
        let freshDevices = hardware.getAllDevices()
        let wasDesiredRunning = desiredRunning
        let owner = self.owner
        Task { @MainActor in
            owner?.applyTopologyChangeOnMain(freshDevices: freshDevices, wasDesiredRunning: wasDesiredRunning)
        }
    }

    private func teardownHardware() {
        backend.stopAll()
        if let aggID = privateAggregateID {
            hardware.destroyAggregateDevice(aggID)
            privateAggregateID = nil
        }
    }

    private func loadHelixUnitIfNeeded(completion: @escaping @Sendable (AVAudioUnit?) -> Void) {
        if let existing = helixUnit {
            completion(existing)
            return
        }

        let desc = AudioComponentDescription(
            componentType: kAudioUnitType_MusicEffect,
            componentSubType: 0x36485041,      // '6HPA' (Helix Native)
            componentManufacturer: 0x4c534958, // 'LSIX' (Line 6)
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard backend.isComponentAvailable(desc) else {
            logger.warning("Helix Native Audio Unit not found on system.")
            let owner = self.owner
            let running = self.desiredRunning
            Task { @MainActor in
                owner?.handleHelixUnavailableOnMain(whileRunning: running)
            }
            completion(nil)
            return
        }

        backend.instantiateAudioUnit(desc) { [weak self] audioUnit, error in
            guard let self = self else { return }
            // Boxing is safe because AVAudioUnit is Sendable; SDKs before macOS 27 just do not declare it.
            let loaded = UncheckedSendable(value: audioUnit)
            self.audioQueue.async {
                guard let au = loaded.value else {
                    let msg = error?.localizedDescription ?? "Unknown error"
                    self.logger.error("Failed to instantiate Helix Native: \(msg, privacy: .public)")
                    let owner = self.owner
                    Task { @MainActor in
                        owner?.handleHelixLoadFailureOnMain(message: "Load failed: \(msg)")
                    }
                    completion(nil)
                    return
                }

                self.helixUnit = au
                self.backend.preparePassively(audioUnit: au, ringBuffer: self.ringBuffer)
                let owner = self.owner
                let unit = UncheckedSendable(value: au)
                Task { @MainActor in
                    owner?.handleHelixLoadedOnMain(unit: unit.value)
                    self.audioQueue.async {
                        completion(unit.value)
                    }
                }
            }
        }
    }

    private func configureAndRun(version: Int, snapshot: RoutingSnapshot) {
        guard configVersion == version, desiredRunning else { return }

        teardownHardware()

        guard let input = snapshot.input, let output = snapshot.output else {
            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartFailureOnMain(version: version, message: "Input or output device not selected.")
            }
            return
        }

        if helixUnit == nil {
            let desc = AudioComponentDescription(
                componentType: kAudioUnitType_MusicEffect,
                componentSubType: 0x36485041,
                componentManufacturer: 0x4c534958,
                componentFlags: 0,
                componentFlagsMask: 0
            )
            if backend.isComponentAvailable(desc) {
                loadHelixUnitIfNeeded { [weak self] au in
                    guard let self = self, au != nil else { return }
                    self.configureAndRun(version: version, snapshot: snapshot)
                }
                return
            }
        }

        var targetDeviceID = output.deviceID
        var subChannelCounts: [Int]? = nil

        if output.isMultiOutput {
            let subUIDs = hardware.getSubDeviceUIDs(for: output.deviceID)
            subChannelCounts = subUIDs.compactMap { hardware.getDeviceID(for: $0) }
                .map { hardware.getChannelCount(deviceID: $0, isInput: false) }
            if let aggID = hardware.createMultiOutputAggregate(for: output.deviceID) {
                targetDeviceID = aggID
                privateAggregateID = aggID
            }
        }

        applyHardwareBufferSize(snapshot: snapshot, targetOutputDeviceID: targetDeviceID)

        let nominalOutRate = hardware.getNominalSampleRate(deviceID: targetDeviceID)
        let targetSampleRate: Float64 = (nominalOutRate > 0) ? nominalOutRate : ((output.sampleRate > 0) ? output.sampleRate : 48000.0)

        var captureSampleRate = hardware.getNominalSampleRate(deviceID: input.deviceID)
        if captureSampleRate <= 0 {
            captureSampleRate = input.sampleRate > 0 ? input.sampleRate : targetSampleRate
        }

        if abs(captureSampleRate - targetSampleRate) > 1.0 {
            if hardware.setNominalSampleRate(deviceID: input.deviceID, sampleRate: targetSampleRate) {
                for _ in 0..<12 {
                    Thread.sleep(forTimeInterval: 0.025)
                    guard configVersion == version, desiredRunning else { return }
                    let updated = hardware.getNominalSampleRate(deviceID: input.deviceID)
                    if abs(updated - targetSampleRate) <= 1.0 {
                        captureSampleRate = updated
                        break
                    }
                }
            }
        }

        let totalOutputChannels = hardware.getChannelCount(deviceID: targetDeviceID, isInput: false)

        do {
            try backend.configureAndStart(
                audioUnit: helixUnit,
                inputDeviceID: input.deviceID,
                inputChannel: snapshot.inputChannel,
                captureSampleRate: captureSampleRate,
                targetOutputDeviceID: targetDeviceID,
                targetSampleRate: targetSampleRate,
                totalOutputChannels: totalOutputChannels,
                subDeviceChannelCounts: subChannelCounts,
                bufferSize: snapshot.bufferSize,
                ringBuffer: ringBuffer,
                shouldStart: true
            )

            let inLatency = hardware.getDeviceLatencyFrames(deviceID: input.deviceID, isInput: true)
            let outLatency = hardware.getDeviceLatencyFrames(deviceID: targetDeviceID, isInput: false)
            let effectiveOutBuf = hardware.getBufferSize(deviceID: targetDeviceID)
            let activeBuf = effectiveOutBuf > 0 ? effectiveOutBuf : snapshot.bufferSize
            let ringFrames = UInt32(AudioRingBuffer.targetLatencyFrames(for: activeBuf))
            let totalFrames = Double(inLatency + outLatency + activeBuf + activeBuf + ringFrames)
            let latencyMs = (totalFrames / targetSampleRate) * 1000.0

            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartedOnMain(version: version, latencyMs: latencyMs)
            }
        } catch {
            logger.error("Failed to start audio engine: \(error.localizedDescription, privacy: .public)")
            teardownHardware()
            let errMsg = error.localizedDescription
            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartFailureOnMain(version: version, message: "Start failed: \(errMsg)")
            }
        }
    }

    private func applyHardwareBufferSize(snapshot: RoutingSnapshot, targetOutputDeviceID: AudioDeviceID?) {
        let size = snapshot.bufferSize
        if let output = snapshot.output {
            if output.isMultiOutput {
                for subUID in hardware.getSubDeviceUIDs(for: output.deviceID) {
                    if let subID = hardware.getDeviceID(for: subUID) {
                        _ = hardware.setBufferSize(deviceID: subID, size: size)
                    }
                }
                if let aggID = targetOutputDeviceID {
                    _ = hardware.setBufferSize(deviceID: aggID, size: size)
                }
            } else {
                _ = hardware.setBufferSize(deviceID: output.deviceID, size: size)
            }
        }
        if let input = snapshot.input {
            _ = hardware.setBufferSize(deviceID: input.deviceID, size: size)
        }

        if let output = snapshot.output {
            let actual = hardware.getBufferSize(deviceID: targetOutputDeviceID ?? output.deviceID)
            if actual > 0 && actual != size {
                ringBuffer.setTargetBufferSize(actual)
                let owner = self.owner
                Task { @MainActor in
                    owner?.applyClampedBufferSizeOnMain(actual)
                }
            }
        }
    }
}

/// Token managing the lifetime of a block-based `NotificationCenter` observer.
/// Safe to release from any thread.
final class NotificationObserverToken: @unchecked Sendable {
    private let observer: NSObjectProtocol

    init(_ observer: NSObjectProtocol) {
        self.observer = observer
    }

    deinit {
        NotificationCenter.default.removeObserver(observer)
    }
}

/// Manages audio hardware routing, Line 6 Helix Native AU hosting, preset persistence, and metering.
@MainActor
public final class AudioEngineManager: ObservableObject {
    public let meterModel = AudioMeterModel()

    @Published public private(set) var engineState: EngineState = .idle
    @Published public private(set) var helixUnit: AVAudioUnit? = nil
    @Published public private(set) var availableDevices: [AudioDevice] = []
    @Published public private(set) var isHelixAvailable: Bool = true
    @Published public private(set) var micPermissionDenied: Bool = false
    @Published public private(set) var estimatedRoundTripLatencyMs: Double? = nil

    public var isRunning: Bool { engineState == .running }
    public var isBusy: Bool { engineState == .loadingPlugin || engineState == .starting }
    public var statusMessage: String { engineState.statusText }

    public var hasAcousticFeedbackRisk: Bool {
        guard let input = selectedInputDevice, let output = selectedOutputDevice else { return false }
        let inIsBuiltIn = input.uid.contains("BuiltInMicrophone") ||
            (input.name.localizedCaseInsensitiveContains("MacBook") && input.name.localizedCaseInsensitiveContains("Microphone"))
        let outIsBuiltIn = output.uid.contains("BuiltInSpeaker") ||
            (output.name.localizedCaseInsensitiveContains("MacBook") && output.name.localizedCaseInsensitiveContains("Speaker"))
        return inIsBuiltIn && outIsBuiltIn
    }

    @Published public var selectedInputDevice: AudioDevice? = nil {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            logger.info("Selected input device changed: \(self.selectedInputDevice?.name ?? "None", privacy: .public)")
            if let dev = selectedInputDevice {
                userDefaults.set(dev.uid, forKey: Keys.selectedInputUID)
                if selectedInputChannel >= dev.inputChannels {
                    isSuppressingDidSet = true
                    selectedInputChannel = max(0, dev.inputChannels - 1)
                    userDefaults.set(selectedInputChannel, forKey: Keys.selectedInputChannel)
                    isSuppressingDidSet = false
                }
            }
            scheduleReconfigurationIfNeeded()
        }
    }

    @Published public var selectedOutputDevice: AudioDevice? = nil {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            logger.info("Selected output device changed: \(self.selectedOutputDevice?.name ?? "None", privacy: .public)")
            if let dev = selectedOutputDevice {
                userDefaults.set(dev.uid, forKey: Keys.selectedOutputUID)
            }
            scheduleReconfigurationIfNeeded()
        }
    }

    @Published public var selectedInputChannel: Int = 0 {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            userDefaults.set(selectedInputChannel, forKey: Keys.selectedInputChannel)
            logger.info("Selected input channel changed: \(self.selectedInputChannel + 1)")
            scheduleReconfigurationIfNeeded()
        }
    }

    @Published public var selectedBufferSize: UInt32 = 128 {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            userDefaults.set(Int(selectedBufferSize), forKey: Keys.selectedBufferSize)
            logger.info("Selected buffer size changed: \(self.selectedBufferSize)")
            ringBuffer.setTargetBufferSize(selectedBufferSize)
            worker.applyBufferSizeIfRunning(snapshot: currentSnapshot())
        }
    }

    @Published public var isBypassed: Bool = false {
        didSet {
            guard isInitialized, !isSuppressingDidSet else { return }
            userDefaults.set(isBypassed, forKey: Keys.isBypassed)
            logger.info("Bypass toggled: \(self.isBypassed)")
            helixUnit?.auAudioUnit.shouldBypassEffect = isBypassed
        }
    }

    public static let availableBufferSizes: [UInt32] = [32, 64, 128, 256, 512]

    private enum Keys {
        static let selectedInputUID = "pluck.selectedInputUID"
        static let selectedOutputUID = "pluck.selectedOutputUID"
        static let selectedInputChannel = "pluck.selectedInputChannel"
        static let selectedBufferSize = "pluck.selectedBufferSize"
        static let isBypassed = "pluck.isBypassed"
    }

    private let hardware: AudioHardwareProviding
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private let customStateDirectoryURL: URL?
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "AudioEngine")

    private let ringBuffer = AudioRingBuffer(capacity: 16384)
    private lazy var worker: AudioQueueWorker = {
        AudioQueueWorker(owner: self, hardware: hardware, backend: backendInstance, ringBuffer: ringBuffer)
    }()
    private let backendInstance: AudioBackendControlling
    private let microphonePermission: MicrophonePermissionProviding

    /// Test hook called after each engine-start callback from the worker, including stale ones.
    var engineStartCallbackObserver: (() -> Void)?

    private var isInitialized = false
    private var isActivated = false
    private var isSuppressingDidSet = false
    private var latestPublishedVersion: Int = 0
    private var pendingReconfigWorkItem: DispatchWorkItem?
    private var meterTimer: Timer?
    private var activityToken: NSObjectProtocol? = nil
    private var deviceListenerToken: DeviceListenerToken?
    private var engineConfigObserver: NotificationObserverToken?

    public convenience init(autoActivate: Bool = false) {
        self.init(
            hardware: SystemAudioHardware(),
            backend: nil,
            userDefaults: .standard,
            fileManager: .default,
            stateDirectoryURL: nil,
            autoActivate: autoActivate
        )
    }

    init(
        hardware: AudioHardwareProviding,
        backend: AudioBackendControlling?,
        microphonePermission: MicrophonePermissionProviding = SystemMicrophonePermission(),
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        stateDirectoryURL: URL? = nil,
        autoActivate: Bool = false
    ) {
        self.hardware = hardware
        self.backendInstance = backend ?? LiveAudioBackend()
        self.microphonePermission = microphonePermission
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.customStateDirectoryURL = stateDirectoryURL

        let devices = hardware.getAllDevices()
        self.availableDevices = devices

        let savedInUID = userDefaults.string(forKey: Keys.selectedInputUID)
        let savedOutUID = userDefaults.string(forKey: Keys.selectedOutputUID)
        let savedChannel = userDefaults.object(forKey: Keys.selectedInputChannel) as? Int
        let savedBufferSize = userDefaults.object(forKey: Keys.selectedBufferSize) as? Int
        let savedBypass = userDefaults.object(forKey: Keys.isBypassed) as? Bool

        let defaultInID = hardware.getDefaultDeviceID(isInput: true)
        let defaultOutID = hardware.getDefaultDeviceID(isInput: false)

        self.selectedInputDevice = devices.first(where: { $0.uid == savedInUID })
            ?? devices.first(where: { $0.deviceID == defaultInID })
            ?? devices.first(where: { $0.inputChannels > 0 })

        self.selectedOutputDevice = devices.first(where: { $0.uid == savedOutUID })
            ?? devices.first(where: { $0.deviceID == defaultOutID })
            ?? devices.first(where: { $0.outputChannels > 0 })

        if let ch = savedChannel, let dev = selectedInputDevice, ch >= 0, ch < dev.inputChannels {
            self.selectedInputChannel = ch
        }
        if let buf = savedBufferSize, buf > 0 {
            self.selectedBufferSize = UInt32(buf)
        }
        if let bypass = savedBypass {
            self.isBypassed = bypass
        }

        self.ringBuffer.setTargetBufferSize(self.selectedBufferSize)
        self.isInitialized = true

        if autoActivate {
            activate()
        }
    }

    // MARK: - Persistence

    public var pluginStateURL: URL? {
        let baseDir: URL
        if let custom = customStateDirectoryURL {
            baseDir = custom
        } else {
            guard let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                return nil
            }
            baseDir = appSupport.appendingPathComponent("Pluck", isDirectory: true)
        }
        if !fileManager.fileExists(atPath: baseDir.path) {
            try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
        }
        return baseDir.appendingPathComponent("preset.plist")
    }

    public func savePluginState() {
        guard let au = helixUnit?.auAudioUnit,
              let state = au.fullState,
              let url = pluginStateURL else { return }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            try data.write(to: url, options: .atomic)
            logger.info("Saved plugin preset state to \(url.path, privacy: .public)")
        } catch {
            logger.error("Failed to save plugin preset state: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func restorePluginState(to unit: AVAudioUnit) {
        if let url = pluginStateURL, fileManager.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                if let state = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                    unit.auAudioUnit.fullState = state
                    logger.info("Restored plugin preset state from \(url.path, privacy: .public)")
                }
            } catch {
                logger.error("Failed to restore plugin preset state: \(error.localizedDescription, privacy: .public)")
            }
        }
        unit.auAudioUnit.shouldBypassEffect = isBypassed
    }

    // MARK: - Lifecycle

    /// Passively activates device listeners and loads the Helix Native AU editor without mutating hardware settings.
    public func activate() {
        guard !isActivated else { return }
        isActivated = true
        logger.info("Activating AudioEngineManager...")

        let authStatus = microphonePermission.authorizationStatus()
        if authStatus == .denied || authStatus == .restricted {
            micPermissionDenied = true
        }

        let currentWorker = worker
        deviceListenerToken = hardware.addDevicesListener(queue: currentWorker.audioQueue) {
            currentWorker.handleTopologyChanged()
        }

        engineConfigObserver = NotificationObserverToken(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { notification in
            let changedEngineID = notification.object.map { ObjectIdentifier($0 as AnyObject) }
            currentWorker.audioQueue.async {
                guard currentWorker.activeEngineMatches(changedEngineID) else { return }
                currentWorker.handleTopologyChanged()
            }
        })

        engineState = .loadingPlugin
        currentWorker.activatePassively()
    }

    public func checkAndRequestMicrophoneAccess(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        switch microphonePermission.authorizationStatus() {
        case .authorized:
            micPermissionDenied = false
            completion(true)
        case .notDetermined:
            microphonePermission.requestAccess { granted in
                Task { @MainActor in
                    self.micPermissionDenied = !granted
                    if !granted {
                        self.engineState = .error("Microphone access denied in System Settings.")
                    }
                    completion(granted)
                }
            }
        case .denied, .restricted:
            micPermissionDenied = true
            engineState = .error("Microphone access denied in System Settings.")
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    public func startEngine() {
        guard !isRunning else { return }
        activate()

        checkAndRequestMicrophoneAccess { [weak self] granted in
            guard let self = self, granted else { return }
            self.pendingReconfigWorkItem?.cancel()
            self.pendingReconfigWorkItem = nil

            let snapshot = self.currentSnapshot()
            self.latestPublishedVersion += 1
            let version = self.latestPublishedVersion
            self.logger.info("Starting audio engine (version \(version))...")
            self.engineState = .starting
            self.worker.start(version: version, snapshot: snapshot)
        }
    }

    public func stopEngine() {
        pendingReconfigWorkItem?.cancel()
        pendingReconfigWorkItem = nil
        savePluginState()

        latestPublishedVersion += 1
        let version = latestPublishedVersion

        stopMeterTimer()
        endActivityAssertion()
        estimatedRoundTripLatencyMs = nil
        engineState = (helixUnit != nil) ? .ready : .idle

        worker.stop(version: version)
    }

    /// Synchronously stops audio hardware and cleans up private aggregates before app termination.
    public func stopEngineSynchronouslyForTermination() {
        pendingReconfigWorkItem?.cancel()
        pendingReconfigWorkItem = nil
        savePluginState()
        stopMeterTimer()
        endActivityAssertion()
        worker.stopSynchronously()
    }

    public func toggleBypass() {
        isBypassed.toggle()
    }

    /// Returns a diagnostic summary string suitable for GitHub bug reports.
    public func buildDiagnosticsReport() -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let latencyText = estimatedRoundTripLatencyMs.map { String(format: "%.2f ms", $0) } ?? "N/A"
        return """
        Pluck Diagnostics
        - App Version: \(appVersion) (\(buildNumber))
        - macOS: \(osVersion)
        - Engine State: \(engineState.statusText)
        - Helix Native Available: \(isHelixAvailable)
        - Input Device: \(selectedInputDevice?.name ?? "None") [\(selectedInputDevice?.uid ?? "-")] (Ch \(selectedInputChannel + 1), \(Int(selectedInputDevice?.sampleRate ?? 0)) Hz)
        - Output Device: \(selectedOutputDevice?.name ?? "None") [\(selectedOutputDevice?.uid ?? "-")] (\(Int(selectedOutputDevice?.sampleRate ?? 0)) Hz, multiOut=\(selectedOutputDevice?.isMultiOutput ?? false))
        - Buffer Size: \(selectedBufferSize) samples
        - Est. Round-Trip Latency: \(latencyText)
        - Bypassed: \(isBypassed)
        """
    }

    // MARK: - Worker Callbacks (@MainActor)

    fileprivate func handleHelixUnavailableOnMain(whileRunning: Bool) {
        isHelixAvailable = false
        if !whileRunning {
            engineState = .error("Helix Native not installed.")
        }
    }

    fileprivate func handleHelixLoadFailureOnMain(message: String) {
        engineState = .error(message)
    }

    fileprivate func handleHelixLoadedOnMain(unit: AVAudioUnit) {
        isHelixAvailable = true
        restorePluginState(to: unit)
        helixUnit = unit
        if engineState == .loadingPlugin {
            engineState = .ready
        }
    }

    fileprivate func handleEngineStartedOnMain(version: Int, latencyMs: Double) {
        defer { engineStartCallbackObserver?() }
        guard latestPublishedVersion == version else { return }
        logger.info("Audio engine active (est. latency \(latencyMs, format: .fixed(precision: 1)) ms).")
        estimatedRoundTripLatencyMs = latencyMs
        beginActivityAssertion()
        startMeterTimer()
        engineState = .running
    }

    fileprivate func handleEngineStartFailureOnMain(version: Int, message: String) {
        guard latestPublishedVersion == version else { return }
        estimatedRoundTripLatencyMs = nil
        engineState = .error(message)
    }

    fileprivate func applyClampedBufferSizeOnMain(_ actual: UInt32) {
        isSuppressingDidSet = true
        selectedBufferSize = actual
        userDefaults.set(Int(actual), forKey: Keys.selectedBufferSize)
        isSuppressingDidSet = false
    }

    fileprivate func applyTopologyChangeOnMain(freshDevices: [AudioDevice], wasDesiredRunning: Bool) {
        availableDevices = freshDevices

        let currentIn = selectedInputDevice
        let currentOut = selectedOutputDevice

        var missingName: String? = nil
        var updatedIn = currentIn
        var updatedOut = currentOut

        if let curIn = currentIn {
            if let match = freshDevices.first(where: { $0.uid == curIn.uid }) {
                updatedIn = match
            } else {
                missingName = curIn.name
                updatedIn = freshDevices.first(where: { $0.inputChannels > 0 })
            }
        }

        if let curOut = currentOut {
            if let match = freshDevices.first(where: { $0.uid == curOut.uid }) {
                updatedOut = match
            } else {
                if missingName == nil { missingName = curOut.name }
                updatedOut = freshDevices.first(where: { $0.outputChannels > 0 })
            }
        }

        isSuppressingDidSet = true
        selectedInputDevice = updatedIn
        selectedOutputDevice = updatedOut
        if let dev = updatedIn, selectedInputChannel >= dev.inputChannels {
            selectedInputChannel = max(0, dev.inputChannels - 1)
        }
        isSuppressingDidSet = false

        if let disconnected = missingName, wasDesiredRunning {
            // Acoustic safety: never auto-switch to built-in mic while live!
            pendingReconfigWorkItem?.cancel()
            pendingReconfigWorkItem = nil
            latestPublishedVersion += 1
            let version = latestPublishedVersion
            stopMeterTimer()
            endActivityAssertion()
            estimatedRoundTripLatencyMs = nil
            engineState = .error("Audio device '\(disconnected)' disconnected. Engine stopped.")
            worker.stop(version: version)
        }
    }

    // MARK: - Private MainActor Helpers

    private func currentSnapshot() -> RoutingSnapshot {
        RoutingSnapshot(
            input: selectedInputDevice,
            output: selectedOutputDevice,
            inputChannel: selectedInputChannel,
            bufferSize: selectedBufferSize,
            isBypassed: isBypassed
        )
    }

    private func scheduleReconfigurationIfNeeded() {
        guard isActivated else { return }
        pendingReconfigWorkItem?.cancel()

        let snapshot = currentSnapshot()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.latestPublishedVersion += 1
            let version = self.latestPublishedVersion
            let wasLive = self.isRunning || self.engineState == .starting
            if wasLive {
                self.stopMeterTimer()
                self.endActivityAssertion()
                self.engineState = .starting
            }
            self.worker.reconfigureIfRunning(version: version, snapshot: snapshot)
        }
        pendingReconfigWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: workItem)
    }

    private func beginActivityAssertion() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Live Audio Hosting"
        )
    }

    private func endActivityAssertion() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func startMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor in
                guard let self = self, self.isRunning else { return }
                let (inRMS, inPeak) = self.ringBuffer.consumeInputMetrics()
                let (outRMS, outPeak) = self.ringBuffer.consumeOutputMetrics()
                self.meterModel.update(inputRMS: inRMS, inputPeak: inPeak, outputRMS: outRMS, outputPeak: outPeak)
            }
        }
    }

    private func stopMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
        meterModel.reset()
    }
}
