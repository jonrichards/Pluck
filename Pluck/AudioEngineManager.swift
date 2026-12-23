import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Accelerate
import os

/// Strongly typed lifecycle state for `AudioEngineManager`.
public enum EngineState: Equatable, Sendable {
    case idle
    case loadingPlugin(SupportedPlugin)
    case ready(SupportedPlugin, stoppedForSwitch: Bool)
    case starting
    case running
    case error(String)

    public var statusText: String {
        switch self {
        case .idle:
            return "Ready. Select devices and Start Engine."
        case .loadingPlugin(let plugin):
            return "Loading \(plugin.displayName)..."
        case .ready(let plugin, let stoppedForSwitch):
            if stoppedForSwitch {
                return "\(plugin.displayName) loaded — press Ctrl+Space to resume."
            }
            return "\(plugin.displayName) loaded."
        case .starting:
            return "Starting Audio Engine..."
        case .running:
            return "Engine active."
        case .error(let message):
            return message
        }
    }

    public var isLoadingPlugin: Bool {
        if case .loadingPlugin = self { return true }
        return false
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
    /// Whether the output engine is rendering; false once it has stopped itself after a configuration change.
    var isEngineRunning: Bool { get }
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
    func midiScheduleBlock(for audioUnit: AVAudioUnit?) -> AUScheduleMIDIEventBlock?
}

extension AudioBackendControlling {
    func midiScheduleBlock(for audioUnit: AVAudioUnit?) -> AUScheduleMIDIEventBlock? {
        audioUnit?.auAudioUnit.scheduleMIDIEventBlock
    }
}

/// Production audio backend driving `AVAudioEngine` and `AudioInputCapturer`.
/// Must only be accessed from `AudioQueueWorker.audioQueue`.
final class LiveAudioBackend: AudioBackendControlling, @unchecked Sendable {
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var inputCapturer: AudioInputCapturer?

    var activeEngineID: ObjectIdentifier? { ObjectIdentifier(engine) }
    var isEngineRunning: Bool { engine.isRunning }

    func isComponentAvailable(_ desc: AudioComponentDescription) -> Bool {
        var mutableDesc = desc
        return AudioComponentFindNext(nil, &mutableDesc) != nil
    }

    func instantiateAudioUnit(_ desc: AudioComponentDescription, completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void) {
        // In-process, so the editor resizes in step with Pluck's own layout (an out-of-process
        // editor is a remote view that can't keep up with the sidebar slide). Helix Native and
        // Helix Stadium Native share Objective-C class names, so `PluginProcessGuard` lets only
        // one of them reach this call per process: switching to the other relaunches Pluck.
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
        newEngine.connect(srcNode, to: audioUnit, fromBus: 0, toBus: 0, format: monoFormat)
        newEngine.connect(audioUnit, to: newEngine.mainMixerNode, fromBus: 0, toBus: 0, format: stereoFormat)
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
            throw NSError(domain: "LiveAudioBackend", code: -1, userInfo: [NSLocalizedDescriptionKey: "Audio Unit plugin is not loaded."])
        }

        let newEngine = AVAudioEngine()
        self.engine = newEngine

        ringBuffer.prepareForStart(bufferSize: bufferSize)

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

        newEngine.connect(srcNode, to: au, fromBus: 0, toBus: 0, format: monoFormat)
        newEngine.connect(au, to: newEngine.mainMixerNode, fromBus: 0, toBus: 0, format: stereoFormat)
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

/// Error reported when a plugin may not load because this process is reserved for another one.
struct PluginProcessReservedError: LocalizedError {
    let reserved: SupportedPlugin
    let requested: SupportedPlugin

    var errorDescription: String? {
        "Pluck has already loaded \(reserved.displayName) and must restart to load \(requested.displayName)."
    }
}

/// Reserves this process for the first Line 6 plugin it attempts to load and refuses any other.
/// The reservation is never released, even when the load fails or its completion arrives late.
final class PluginProcessGuard: @unchecked Sendable {
    typealias Loader = (AudioComponentDescription, @escaping @Sendable (AVAudioUnit?, Error?) -> Void) -> Void

    /// The reservation shared by the app's production loader.
    static let shared = PluginProcessGuard()

    private let lock = NSLock()
    private var reserved: SupportedPlugin?

    /// The plugin this process is reserved for, or nil before the first load attempt.
    var reservedPlugin: SupportedPlugin? {
        lock.lock()
        defer { lock.unlock() }
        return reserved
    }

    /// Reserves this process for `plugin`, returning false when another plugin already holds it.
    @discardableResult
    func reserve(_ plugin: SupportedPlugin) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let reserved, reserved != plugin {
            return false
        }
        reserved = plugin
        return true
    }

    /// Instantiates `plugin` through `loader` once this process is reserved for it.
    /// Fails without calling `loader` when another plugin holds the reservation.
    func instantiate(
        _ plugin: SupportedPlugin,
        using loader: Loader,
        completion: @escaping @Sendable (AVAudioUnit?, Error?) -> Void
    ) {
        guard reserve(plugin) else {
            completion(nil, PluginProcessReservedError(reserved: reservedPlugin ?? plugin, requested: plugin))
            return
        }
        loader(plugin.componentDescription, completion)
    }
}

/// Serializes all hardware, CoreAudio aggregate, and `AVAudioEngine` mutations onto `audioQueue`.
private final class AudioQueueWorker: @unchecked Sendable {
    let audioQueue = DispatchQueue(label: "pl.tepper.pluck.audioQueue", qos: .userInitiated)
    private let hardware: AudioHardwareProviding
    private let backend: AudioBackendControlling
    private let pluginGuard: PluginProcessGuard
    private let ringBuffer: AudioRingBuffer
    private let midiManager: MIDIManager
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "AudioEngine")

    private var configVersion: Int = 0
    private var pluginLoadGeneration: Int = 0
    private var desiredRunning: Bool = false
    private var failedStartMessage: String? = nil
    private var privateAggregateID: AudioDeviceID? = nil
    private var activeUnit: AVAudioUnit? = nil
    private var activePlugin: SupportedPlugin? = nil
    private var liveLatencyContext: LatencyContext? = nil
    private weak var owner: AudioEngineManager?

    /// What the round-trip latency estimate of the running stream is computed from.
    private struct LatencyContext {
        let inputDeviceID: AudioDeviceID
        let outputDeviceID: AudioDeviceID
        let sampleRate: Float64
        /// The ring buffer's cushion, which is only established when the stream starts.
        let ringFrames: UInt32
    }

    init(
        owner: AudioEngineManager,
        hardware: AudioHardwareProviding,
        backend: AudioBackendControlling,
        pluginGuard: PluginProcessGuard,
        ringBuffer: AudioRingBuffer,
        midiManager: MIDIManager
    ) {
        self.owner = owner
        self.hardware = hardware
        self.backend = backend
        self.pluginGuard = pluginGuard
        self.ringBuffer = ringBuffer
        self.midiManager = midiManager
    }

    func activeEngineMatches(_ engineID: ObjectIdentifier?) -> Bool {
        guard let engineID = engineID else { return true }
        return engineID == backend.activeEngineID
    }

    func activatePassively(plugin: SupportedPlugin, loadGeneration: Int) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.hardware.destroyAllOrphanedAggregateDevices()
            self.pluginLoadGeneration = loadGeneration
            self.loadPluginIfNeeded(plugin, generation: loadGeneration, stoppedFromLive: false) { _ in }
        }
    }

    func switchPlugin(to plugin: SupportedPlugin, loadGeneration: Int, stopVersion: Int, stoppedFromLive: Bool) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.configVersion = stopVersion
            self.desiredRunning = false
            self.failedStartMessage = nil
            self.pluginLoadGeneration = loadGeneration
            self.teardownHardware()
            self.activeUnit = nil
            self.activePlugin = nil
            self.loadPluginIfNeeded(plugin, generation: loadGeneration, stoppedFromLive: stoppedFromLive) { _ in }
        }
    }

    func start(version: Int, plugin: SupportedPlugin, loadGeneration: Int, snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.configVersion = version
            self.desiredRunning = true
            self.failedStartMessage = nil
            self.configureAndRun(version: version, plugin: plugin, loadGeneration: loadGeneration, snapshot: snapshot)
        }
    }

    func reconfigureIfRunning(version: Int, plugin: SupportedPlugin, loadGeneration: Int, snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.desiredRunning else {
                if let message = self.failedStartMessage {
                    let owner = self.owner
                    Task { @MainActor in
                        owner?.handleReconfigurationAfterFailedStartOnMain(version: version, message: message)
                    }
                }
                return
            }
            self.configVersion = version
            self.configureAndRun(version: version, plugin: plugin, loadGeneration: loadGeneration, snapshot: snapshot)
        }
    }

    func applyBufferSizeIfRunning(snapshot: RoutingSnapshot) {
        audioQueue.async { [weak self] in
            guard let self = self, self.desiredRunning else { return }
            self.applyHardwareBufferSize(snapshot: snapshot, targetOutputDeviceID: self.privateAggregateID ?? snapshot.output?.deviceID)

            guard let context = self.liveLatencyContext else { return }
            let latency = self.estimatedLatencyMs(for: context, fallbackBufferSize: snapshot.bufferSize)
            let version = self.configVersion
            let owner = self.owner
            Task { @MainActor in
                owner?.handleLatencyChangedOnMain(version: version, latencyMs: latency.total, pluginLatencyMs: latency.plugin)
            }
        }
    }

    private func estimatedLatencyMs(for context: LatencyContext, fallbackBufferSize: UInt32) -> (total: Double, plugin: Double) {
        let inLatency = hardware.getDeviceLatencyFrames(deviceID: context.inputDeviceID, isInput: true)
        let outLatency = hardware.getDeviceLatencyFrames(deviceID: context.outputDeviceID, isInput: false)
        let effectiveOutBuf = hardware.getBufferSize(deviceID: context.outputDeviceID)
        let activeBuf = effectiveOutBuf > 0 ? effectiveOutBuf : fallbackBufferSize
        let totalFrames = Double(inLatency + outLatency + activeBuf + activeBuf + context.ringFrames)
        let hardwareLatencyMs = (totalFrames / context.sampleRate) * 1000.0
        let auLatencyMs = max(0.0, (activeUnit?.auAudioUnit.latency ?? 0.0) * 1000.0)
        return (hardwareLatencyMs + auLatencyMs, auLatencyMs)
    }

    func stop(version: Int) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.configVersion = version
            self.desiredRunning = false
            self.failedStartMessage = nil
            self.teardownHardware()
        }
    }

    func stopSynchronously() {
        audioQueue.sync {
            self.configVersion += 1
            self.desiredRunning = false
            self.failedStartMessage = nil
            self.teardownHardware()
        }
    }

    func handleTopologyChanged(engineConfigurationChanged: Bool = false) {
        let freshDevices = hardware.getAllDevices()
        let wasDesiredRunning = desiredRunning
        // `AVAudioEngine` stops itself before it reports a hardware configuration change.
        let engineStopped = engineConfigurationChanged && wasDesiredRunning && !backend.isEngineRunning
        let owner = self.owner
        Task { @MainActor in
            owner?.applyTopologyChangeOnMain(freshDevices: freshDevices, wasDesiredRunning: wasDesiredRunning, engineStopped: engineStopped)
        }
    }

    private func teardownHardware() {
        midiManager.detachAudioUnitSink()
        liveLatencyContext = nil
        backend.stopAll()
        if let aggID = privateAggregateID {
            hardware.destroyAggregateDevice(aggID)
            privateAggregateID = nil
        }
    }

    private func loadPluginIfNeeded(
        _ plugin: SupportedPlugin,
        generation: Int,
        stoppedFromLive: Bool,
        completion: @escaping @Sendable (AVAudioUnit?) -> Void
    ) {
        guard pluginLoadGeneration == generation else {
            completion(nil)
            return
        }

        if let existing = activeUnit, activePlugin == plugin {
            completion(existing)
            return
        }

        let desc = plugin.componentDescription

        guard backend.isComponentAvailable(desc) else {
            logger.warning("\(plugin.displayName, privacy: .public) Audio Unit not found on system.")
            let owner = self.owner
            let running = self.desiredRunning
            Task { @MainActor in
                owner?.handlePluginUnavailableOnMain(plugin: plugin, generation: generation, whileRunning: running)
            }
            completion(nil)
            return
        }

        let backend = self.backend
        pluginGuard.instantiate(plugin, using: { desc, completion in
            backend.instantiateAudioUnit(desc, completion: completion)
        }) { [weak self] audioUnit, error in
            guard let self = self else { return }
            // Boxing is safe because AVAudioUnit is Sendable; SDKs before macOS 27 just do not declare it.
            let loaded = UncheckedSendable(value: audioUnit)
            self.audioQueue.async {
                guard self.pluginLoadGeneration == generation else {
                    completion(nil)
                    return
                }

                guard let au = loaded.value else {
                    let msg = error?.localizedDescription ?? "Unknown error"
                    self.logger.error("Failed to instantiate \(plugin.displayName, privacy: .public): \(msg, privacy: .public)")
                    let owner = self.owner
                    Task { @MainActor in
                        owner?.handlePluginLoadFailureOnMain(plugin: plugin, generation: generation, message: "Load failed (\(plugin.displayName)): \(msg)")
                    }
                    completion(nil)
                    return
                }

                self.activeUnit = au
                self.activePlugin = plugin
                self.backend.preparePassively(audioUnit: au, ringBuffer: self.ringBuffer)
                let owner = self.owner
                let unit = UncheckedSendable(value: au)
                Task { @MainActor in
                    owner?.handlePluginLoadedOnMain(plugin: plugin, unit: unit.value, generation: generation, stoppedFromLive: stoppedFromLive)
                    self.audioQueue.async {
                        completion(unit.value)
                    }
                }
            }
        }
    }

    private func configureAndRun(version: Int, plugin: SupportedPlugin, loadGeneration: Int, snapshot: RoutingSnapshot) {
        guard configVersion == version, desiredRunning else { return }

        teardownHardware()

        guard let input = snapshot.input, let output = snapshot.output else {
            let message = "Input or output device not selected."
            desiredRunning = false
            failedStartMessage = message
            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartFailureOnMain(version: version, message: message)
            }
            return
        }

        if activeUnit == nil || activePlugin != plugin {
            if backend.isComponentAvailable(plugin.componentDescription) {
                pluginLoadGeneration = loadGeneration
                loadPluginIfNeeded(plugin, generation: loadGeneration, stoppedFromLive: false) { [weak self] au in
                    guard let self = self else { return }
                    guard au != nil else {
                        if self.configVersion == version {
                            self.desiredRunning = false
                        }
                        return
                    }
                    self.configureAndRun(version: version, plugin: plugin, loadGeneration: loadGeneration, snapshot: snapshot)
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

        let effectiveBufferSize = applyHardwareBufferSize(snapshot: snapshot, targetOutputDeviceID: targetDeviceID)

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
                audioUnit: activeUnit,
                inputDeviceID: input.deviceID,
                inputChannel: snapshot.inputChannel,
                captureSampleRate: captureSampleRate,
                targetOutputDeviceID: targetDeviceID,
                targetSampleRate: targetSampleRate,
                totalOutputChannels: totalOutputChannels,
                subDeviceChannelCounts: subChannelCounts,
                bufferSize: effectiveBufferSize,
                ringBuffer: ringBuffer,
                shouldStart: true
            )

            midiManager.attachAudioUnitSink(backend.midiScheduleBlock(for: activeUnit))

            let context = LatencyContext(
                inputDeviceID: input.deviceID,
                outputDeviceID: targetDeviceID,
                sampleRate: targetSampleRate,
                ringFrames: UInt32(AudioRingBuffer.targetLatencyFrames(for: effectiveBufferSize))
            )
            liveLatencyContext = context
            let latency = estimatedLatencyMs(for: context, fallbackBufferSize: effectiveBufferSize)

            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartedOnMain(version: version, latencyMs: latency.total, pluginLatencyMs: latency.plugin)
            }
        } catch {
            logger.error("Failed to start audio engine: \(error.localizedDescription, privacy: .public)")
            let message = "Start failed: \(error.localizedDescription)"
            desiredRunning = false
            failedStartMessage = message
            teardownHardware()
            let owner = self.owner
            Task { @MainActor in
                owner?.handleEngineStartFailureOnMain(version: version, message: message)
            }
        }
    }

    /// Requests the snapshot's buffer size from the hardware and returns the size the output device accepted.
    @discardableResult
    private func applyHardwareBufferSize(snapshot: RoutingSnapshot, targetOutputDeviceID: AudioDeviceID?) -> UInt32 {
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
                return actual
            }
        }
        return size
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

/// Manages audio hardware routing, Line 6 Helix Native / Helix Stadium Native AU hosting, preset persistence, and metering.
@MainActor
public final class AudioEngineManager: ObservableObject {
    public let meterModel = AudioMeterModel()
    public let midiManager: MIDIManager

    @Published public private(set) var engineState: EngineState = .idle
    @Published public private(set) var activeUnit: AVAudioUnit? = nil
    @Published public private(set) var availablePlugins: [SupportedPlugin] = []
    @Published public private(set) var selectedPlugin: SupportedPlugin = .helixNative
    @Published public private(set) var loadedPlugin: SupportedPlugin? = nil

    /// The plugin this process is reserved for: the first one it attempted to load. Plugins load
    /// in-process and Helix Native and Helix Stadium Native define the same Objective-C classes,
    /// which can't be unloaded, so a process must never load the other one.
    public var pluginReservedForProcess: SupportedPlugin? { pluginGuard.reservedPlugin }

    /// Called to switch to a plugin other than the one this process is reserved for. The new
    /// selection and the current plugin's state are saved first; the handler schedules a relaunch
    /// of Pluck and returns whether it could. When it is nil or returns false, the switch is
    /// refused and the previous selection is restored.
    public var relaunchHandler: (@MainActor () -> Bool)? = nil

    /// Whether a relaunch into another plugin has been scheduled and Pluck is about to quit.
    public var isRelaunching: Bool { pendingRelaunch != nil }
    @Published public private(set) var availableDevices: [AudioDevice] = []
    @Published public private(set) var micPermissionDenied: Bool = false
    @Published public private(set) var estimatedRoundTripLatencyMs: Double? = nil
    @Published public private(set) var pluginLatencyMs: Double? = nil

    public var isRunning: Bool { engineState == .running }
    public var isBusy: Bool { engineState.isLoadingPlugin || engineState == .starting || isRelaunching }
    public var statusMessage: String {
        if let pending = pendingRelaunch {
            return "Restarting to load \(pending.plugin.displayName)..."
        }
        return engineState.statusText
    }
    /// Whether the engine was stopped to switch plugins and is waiting for the user to resume it.
    public var showsResumeHint: Bool {
        guard activeUnit != nil, case .ready(_, stoppedForSwitch: true) = engineState else { return false }
        return true
    }
    /// The engine error to show next to a loaded plugin's editor, which stays on screen when the engine fails.
    public var engineErrorMessage: String? {
        guard activeUnit != nil, case .error(let message) = engineState else { return nil }
        return message
    }
    public var hasAnySupportedPlugin: Bool { !availablePlugins.isEmpty }
    public var canSwitchPlugins: Bool { availablePlugins.count > 1 }
    public var windowTitle: String {
        if canSwitchPlugins || !hasAnySupportedPlugin {
            return "Pluck"
        }
        return "Pluck — \(selectedPlugin.displayName)"
    }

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
            activeUnit?.auAudioUnit.shouldBypassEffect = isBypassed
        }
    }

    public static let availableBufferSizes: [UInt32] = [32, 64, 128, 256, 512]

    private enum Keys {
        static let selectedInputUID = "pluck.selectedInputUID"
        static let selectedOutputUID = "pluck.selectedOutputUID"
        static let selectedInputChannel = "pluck.selectedInputChannel"
        static let selectedBufferSize = "pluck.selectedBufferSize"
        static let isBypassed = "pluck.isBypassed"
        static let selectedPlugin = "pluck.selectedPlugin"
        static let resumeHintPlugin = "pluck.resumeHintPlugin"
    }

    private struct PendingRelaunch {
        let plugin: SupportedPlugin
        let previousPlugin: SupportedPlugin
        let previousSavedRawValue: String?
    }

    private let hardware: AudioHardwareProviding
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private let stateDirectoryURL: URL?
    private let logger = Logger(subsystem: "pl.tepper.Pluck", category: "AudioEngine")

    private let ringBuffer = AudioRingBuffer(capacity: 16384)
    private lazy var worker: AudioQueueWorker = {
        AudioQueueWorker(
            owner: self,
            hardware: hardware,
            backend: backendInstance,
            pluginGuard: pluginGuard,
            ringBuffer: ringBuffer,
            midiManager: midiManager
        )
    }()
    private let backendInstance: AudioBackendControlling
    private let pluginGuard: PluginProcessGuard
    private let microphonePermission: MicrophonePermissionProviding

    /// Test hook called after each engine-start callback from the worker, including stale ones.
    var engineStartCallbackObserver: (() -> Void)?

    private var isInitialized = false
    private var isActivated = false
    private var isSuppressingDidSet = false
    private var latestPublishedVersion: Int = 0
    private var pluginLoadGeneration: Int = 0
    private var pendingReconfigWorkItem: DispatchWorkItem?
    @Published private var pendingRelaunch: PendingRelaunch? = nil
    private var resumeHintPlugin: SupportedPlugin?
    private var meterTimer: Timer?
    private var activityToken: NSObjectProtocol? = nil
    private var deviceListenerToken: DeviceListenerToken?
    private var engineConfigObserver: NotificationObserverToken?

    public convenience init(autoActivate: Bool = false) {
        self.init(
            hardware: SystemAudioHardware(),
            backend: nil,
            pluginGuard: .shared,
            midiHardware: SystemMIDIHardware(),
            userDefaults: .standard,
            fileManager: .default,
            stateDirectoryURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Pluck", isDirectory: true),
            autoActivate: autoActivate
        )
    }

    /// Presets are kept in `stateDirectoryURL`, or not kept when it is nil; only the public initializer passes the real directory.
    init(
        hardware: AudioHardwareProviding,
        backend: AudioBackendControlling?,
        pluginGuard: PluginProcessGuard = PluginProcessGuard(),
        microphonePermission: MicrophonePermissionProviding = SystemMicrophonePermission(),
        midiHardware: MIDIHardwareProviding = NoOpMIDIHardware(),
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        stateDirectoryURL: URL?,
        autoActivate: Bool = false
    ) {
        self.hardware = hardware
        self.backendInstance = backend ?? LiveAudioBackend()
        self.pluginGuard = pluginGuard
        self.microphonePermission = microphonePermission
        self.midiManager = MIDIManager(hardware: midiHardware, userDefaults: userDefaults)
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.stateDirectoryURL = stateDirectoryURL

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

        let installedPlugins = Self.detectAvailablePlugins(using: self.backendInstance)
        self.availablePlugins = installedPlugins
        let savedPluginRaw = userDefaults.string(forKey: Keys.selectedPlugin)
        let hasLegacyPreset = self.legacyHelixPresetExists()
        if let initialPlugin = SupportedPlugin.resolveInitialPlugin(
            available: installedPlugins,
            savedRawValue: savedPluginRaw,
            hasLegacyHelixPreset: hasLegacyPreset
        ) {
            self.selectedPlugin = initialPlugin
        }

        self.isInitialized = true

        if autoActivate {
            activate()
        }
    }

    // MARK: - Persistence

    private func legacyHelixPresetExists() -> Bool {
        guard let dir = stateDirectoryURL,
              let legacyName = SupportedPlugin.helixNative.legacyStateFilename else {
            return false
        }
        return fileManager.fileExists(atPath: dir.appendingPathComponent(legacyName).path)
    }

    public func pluginStateURL(for plugin: SupportedPlugin) -> URL? {
        guard let baseDir = stateDirectoryURL else { return nil }
        if !fileManager.fileExists(atPath: baseDir.path) {
            try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
        }
        return baseDir.appendingPathComponent(plugin.stateFilename)
    }

    public func savePluginState() {
        guard let plugin = loadedPlugin,
              let au = activeUnit?.auAudioUnit,
              let state = au.fullState,
              let url = pluginStateURL(for: plugin) else { return }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            try data.write(to: url, options: .atomic)
            logger.info("Saved \(plugin.displayName, privacy: .public) state to \(url.path, privacy: .public)")
        } catch {
            logger.error("Failed to save \(plugin.displayName, privacy: .public) state: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func restorePluginState(to unit: AVAudioUnit, for plugin: SupportedPlugin) {
        let candidateURLs: [URL] = {
            var urls: [URL] = []
            if let primary = pluginStateURL(for: plugin) {
                urls.append(primary)
            }
            if let dir = stateDirectoryURL, let legacyName = plugin.legacyStateFilename {
                urls.append(dir.appendingPathComponent(legacyName))
            }
            return urls
        }()

        if let existingURL = candidateURLs.first(where: { fileManager.fileExists(atPath: $0.path) }) {
            do {
                let data = try Data(contentsOf: existingURL)
                if let state = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                    unit.auAudioUnit.fullState = state
                    logger.info("Restored \(plugin.displayName, privacy: .public) state from \(existingURL.path, privacy: .public)")
                }
            } catch {
                logger.error("Failed to restore \(plugin.displayName, privacy: .public) state: \(error.localizedDescription, privacy: .public)")
            }
        }
        unit.auAudioUnit.shouldBypassEffect = isBypassed
    }

    // MARK: - Plugin Selection & Discovery

    private static func detectAvailablePlugins(using backend: AudioBackendControlling) -> [SupportedPlugin] {
        SupportedPlugin.allCases.filter { backend.isComponentAvailable($0.componentDescription) }
    }

    /// Switches to the requested Line 6 plugin, saving and unloading the current AU safely.
    /// If the engine is currently running, it stops first so the user can resume deliberately.
    public func selectPlugin(_ plugin: SupportedPlugin) {
        guard availablePlugins.contains(plugin), !isRelaunching else { return }
        if plugin == selectedPlugin && activeUnit != nil && !engineState.isError {
            return
        }

        guard pluginGuard.reserve(plugin) else {
            relaunch(into: plugin)
            return
        }

        let wasRunningOrStarting = isRunning || engineState == .starting
        pendingReconfigWorkItem?.cancel()
        pendingReconfigWorkItem = nil

        // Persist the currently loaded unit's state BEFORE mutating selection or tearing down.
        savePluginState()

        stopMeterTimer()
        endActivityAssertion()
        estimatedRoundTripLatencyMs = nil
        pluginLatencyMs = nil

        selectedPlugin = plugin
        userDefaults.set(plugin.rawValue, forKey: Keys.selectedPlugin)

        latestPublishedVersion += 1
        let stopVersion = latestPublishedVersion
        pluginLoadGeneration += 1
        let generation = pluginLoadGeneration

        // Tear down AUv2 Cocoa view synchronously on MainActor before releasing the AVAudioUnit on audioQueue.
        activeUnit = nil
        loadedPlugin = nil
        engineState = .loadingPlugin(plugin)

        let currentWorker = worker
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.pluginLoadGeneration == generation else { return }
            currentWorker.switchPlugin(
                to: plugin,
                loadGeneration: generation,
                stopVersion: stopVersion,
                stoppedFromLive: wasRunningOrStarting
            )
        }
    }

    /// Stops the engine and asks `relaunchHandler` for a new process to load `plugin` in,
    /// because this process is reserved for another plugin.
    private func relaunch(into plugin: SupportedPlugin) {
        let wasRunningOrStarting = isRunning || engineState == .starting
        // Stopping also persists the loaded unit's state before the selection changes.
        stopEngine()

        guard let scheduleRelaunch = relaunchHandler else {
            logger.error("Cannot switch to \(plugin.displayName, privacy: .public): no relaunch handler is set.")
            engineState = .error(Self.relaunchFailureMessage(for: plugin))
            return
        }

        pendingRelaunch = PendingRelaunch(
            plugin: plugin,
            previousPlugin: selectedPlugin,
            previousSavedRawValue: userDefaults.string(forKey: Keys.selectedPlugin)
        )
        selectedPlugin = plugin
        userDefaults.set(plugin.rawValue, forKey: Keys.selectedPlugin)
        if wasRunningOrStarting {
            userDefaults.set(plugin.rawValue, forKey: Keys.resumeHintPlugin)
        }
        logger.info("Relaunching to switch to \(plugin.displayName, privacy: .public)")
        if !scheduleRelaunch() {
            abandonRelaunch()
        }
    }

    /// Restores the selection and saved preference from before a relaunch that did not happen.
    public func abandonRelaunch() {
        guard let pending = pendingRelaunch else { return }
        pendingRelaunch = nil
        selectedPlugin = pending.previousPlugin
        userDefaults.set(pending.previousSavedRawValue, forKey: Keys.selectedPlugin)
        clearSavedResumeHint()
        logger.error("Could not relaunch to switch to \(pending.plugin.displayName, privacy: .public).")
        engineState = .error(Self.relaunchFailureMessage(for: pending.plugin))
    }

    private static func relaunchFailureMessage(for plugin: SupportedPlugin) -> String {
        "Could not restart Pluck to switch to \(plugin.displayName)."
    }

    private func clearSavedResumeHint() {
        let none: String? = nil
        userDefaults.set(none, forKey: Keys.resumeHintPlugin)
    }

    /// Hides the prompt to resume the engine after a plugin switch, leaving the engine stopped.
    public func dismissResumeHint() {
        if case .ready(let plugin, stoppedForSwitch: true) = engineState {
            engineState = .ready(plugin, stoppedForSwitch: false)
        }
    }

    /// Re-attempts loading the currently selected plugin (e.g. after a load failure).
    public func retryLoadingPlugin() {
        rescanPlugins()
        guard availablePlugins.contains(selectedPlugin) else { return }
        selectPlugin(selectedPlugin)
    }

    /// Rescans installed supported plugins and loads one if none is currently active.
    public func rescanPlugins() {
        guard !isRelaunching else { return }
        let hadNoPlugins = availablePlugins.isEmpty
        let detected = Self.detectAvailablePlugins(using: backendInstance)
        availablePlugins = detected

        guard !detected.isEmpty else {
            activeUnit = nil
            loadedPlugin = nil
            engineState = .error("No supported Line 6 plugin installed.")
            return
        }

        if hadNoPlugins || !detected.contains(selectedPlugin),
           let fallback = SupportedPlugin.resolveInitialPlugin(
               available: detected,
               savedRawValue: userDefaults.string(forKey: Keys.selectedPlugin),
               hasLegacyHelixPreset: legacyHelixPresetExists()
           ) {
            if let reserved = pluginGuard.reservedPlugin, reserved != fallback {
                relaunch(into: fallback)
                return
            }
            selectedPlugin = fallback
        }

        if isActivated && activeUnit == nil && !engineState.isLoadingPlugin {
            selectPlugin(selectedPlugin)
        }
    }

    // MARK: - Lifecycle

    /// Passively activates device listeners and loads the active Line 6 AU editor without mutating hardware settings.
    public func activate() {
        guard !isActivated else { return }
        isActivated = true
        logger.info("Activating AudioEngineManager...")
        midiManager.activate()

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
                currentWorker.handleTopologyChanged(engineConfigurationChanged: true)
            }
        })

        // A plugin switch that stopped a live engine leaves a hint for the launch that completes it.
        resumeHintPlugin = userDefaults.string(forKey: Keys.resumeHintPlugin).flatMap(SupportedPlugin.init(rawValue:))
        clearSavedResumeHint()

        let detected = Self.detectAvailablePlugins(using: backendInstance)
        availablePlugins = detected

        guard !detected.isEmpty else {
            engineState = .error("No supported Line 6 plugin installed.")
            return
        }

        if !detected.contains(selectedPlugin),
           let fallback = SupportedPlugin.resolveInitialPlugin(
               available: detected,
               savedRawValue: userDefaults.string(forKey: Keys.selectedPlugin),
               hasLegacyHelixPreset: legacyHelixPresetExists()
           ) {
            selectedPlugin = fallback
        }

        pluginLoadGeneration += 1
        let generation = pluginLoadGeneration
        let targetPlugin = selectedPlugin
        pluginGuard.reserve(targetPlugin)
        engineState = .loadingPlugin(targetPlugin)
        currentWorker.activatePassively(plugin: targetPlugin, loadGeneration: generation)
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
        guard !isRunning, !engineState.isLoadingPlugin, !isRelaunching else { return }
        activate()

        checkAndRequestMicrophoneAccess { [weak self] granted in
            guard let self = self, granted else { return }
            self.pendingReconfigWorkItem?.cancel()
            self.pendingReconfigWorkItem = nil

            let snapshot = self.currentSnapshot()
            self.latestPublishedVersion += 1
            let version = self.latestPublishedVersion
            let plugin = self.selectedPlugin
            let generation = self.pluginLoadGeneration
            self.logger.info("Starting audio engine (version \(version), plugin \(plugin.displayName, privacy: .public))...")
            self.engineState = .starting
            self.worker.start(version: version, plugin: plugin, loadGeneration: generation, snapshot: snapshot)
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
        pluginLatencyMs = nil
        if let loaded = loadedPlugin, activeUnit != nil {
            engineState = .ready(loaded, stoppedForSwitch: false)
        } else if !engineState.isLoadingPlugin {
            engineState = .idle
        }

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
        midiManager.stop()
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
        let pluginLatencyText = pluginLatencyMs.map { String(format: "%.2f ms", $0) } ?? "N/A"
        let installedNames = availablePlugins.isEmpty
            ? "None"
            : availablePlugins.map(\.displayName).joined(separator: ", ")
        let activePluginName = hasAnySupportedPlugin ? selectedPlugin.displayName : "None"
        return """
        Pluck Diagnostics
        - App Version: \(appVersion) (\(buildNumber))
        - macOS: \(osVersion)
        - Engine State: \(engineState.statusText)
        - Active Plugin: \(activePluginName)
        - Installed Plugins: \(installedNames)
        - Input Device: \(selectedInputDevice?.name ?? "None") [\(selectedInputDevice?.uid ?? "-")] (Ch \(selectedInputChannel + 1), \(Int(selectedInputDevice?.sampleRate ?? 0)) Hz)
        - Output Device: \(selectedOutputDevice?.name ?? "None") [\(selectedOutputDevice?.uid ?? "-")] (\(Int(selectedOutputDevice?.sampleRate ?? 0)) Hz, multiOut=\(selectedOutputDevice?.isMultiOutput ?? false))
        - Buffer Size: \(selectedBufferSize) samples
        - Est. Round-Trip Latency: \(latencyText) (Plugin: \(pluginLatencyText))
        - Bypassed: \(isBypassed)
        \(midiManager.buildDiagnosticsSection())
        """
    }

    // MARK: - Worker Callbacks (@MainActor)

    fileprivate func handlePluginUnavailableOnMain(plugin: SupportedPlugin, generation: Int, whileRunning: Bool) {
        guard pluginLoadGeneration == generation else { return }
        availablePlugins = Self.detectAvailablePlugins(using: backendInstance)
        if !whileRunning {
            if availablePlugins.isEmpty {
                engineState = .error("No supported Line 6 plugin installed.")
            } else {
                engineState = .error("\(plugin.displayName) is not installed.")
            }
        }
    }

    fileprivate func handlePluginLoadFailureOnMain(plugin: SupportedPlugin, generation: Int, message: String) {
        guard pluginLoadGeneration == generation else { return }
        activeUnit = nil
        loadedPlugin = nil
        engineState = .error(message)
    }

    fileprivate func handlePluginLoadedOnMain(
        plugin: SupportedPlugin,
        unit: AVAudioUnit,
        generation: Int,
        stoppedFromLive: Bool
    ) {
        guard pluginLoadGeneration == generation else { return }
        restorePluginState(to: unit, for: plugin)
        loadedPlugin = plugin
        activeUnit = unit
        let resumesAfterRelaunch = resumeHintPlugin == plugin
        resumeHintPlugin = nil
        if case .loadingPlugin = engineState {
            engineState = .ready(plugin, stoppedForSwitch: stoppedFromLive || resumesAfterRelaunch)
        }
    }

    fileprivate func handleEngineStartedOnMain(version: Int, latencyMs: Double, pluginLatencyMs: Double) {
        defer { engineStartCallbackObserver?() }
        guard latestPublishedVersion == version else { return }
        logger.info("Audio engine active (est. latency \(latencyMs, format: .fixed(precision: 1)) ms, plugin \(pluginLatencyMs, format: .fixed(precision: 1)) ms).")
        estimatedRoundTripLatencyMs = latencyMs
        self.pluginLatencyMs = pluginLatencyMs
        beginActivityAssertion()
        startMeterTimer()
        engineState = .running
    }

    /// Settles a reconfiguration that was queued behind a start that then failed.
    fileprivate func handleReconfigurationAfterFailedStartOnMain(version: Int, message: String) {
        guard engineState == .starting else { return }
        handleEngineStartFailureOnMain(version: version, message: message)
    }

    fileprivate func handleEngineStartFailureOnMain(version: Int, message: String) {
        guard latestPublishedVersion == version else { return }
        estimatedRoundTripLatencyMs = nil
        pluginLatencyMs = nil
        engineState = .error(message)
    }

    fileprivate func handleLatencyChangedOnMain(version: Int, latencyMs: Double, pluginLatencyMs: Double) {
        guard latestPublishedVersion == version, isRunning else { return }
        estimatedRoundTripLatencyMs = latencyMs
        self.pluginLatencyMs = pluginLatencyMs
    }

    fileprivate func applyClampedBufferSizeOnMain(_ actual: UInt32) {
        isSuppressingDidSet = true
        selectedBufferSize = actual
        userDefaults.set(Int(actual), forKey: Keys.selectedBufferSize)
        isSuppressingDidSet = false
    }

    fileprivate func applyTopologyChangeOnMain(freshDevices: [AudioDevice], wasDesiredRunning: Bool, engineStopped: Bool) {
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
            stopAfterHardwareChange(message: "Audio device '\(disconnected)' disconnected. Engine stopped.")
        } else if engineStopped, isRunning {
            // The output engine is silent now, so say so and let the user restart deliberately.
            stopAfterHardwareChange(message: "Audio device configuration changed. Engine stopped.")
        }
    }

    private func stopAfterHardwareChange(message: String) {
        pendingReconfigWorkItem?.cancel()
        pendingReconfigWorkItem = nil
        latestPublishedVersion += 1
        let version = latestPublishedVersion
        stopMeterTimer()
        endActivityAssertion()
        estimatedRoundTripLatencyMs = nil
        pluginLatencyMs = nil
        engineState = .error(message)
        worker.stop(version: version)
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
        guard isActivated, !isRelaunching else { return }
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
            let plugin = self.selectedPlugin
            let generation = self.pluginLoadGeneration
            self.worker.reconfigureIfRunning(version: version, plugin: plugin, loadGeneration: generation, snapshot: snapshot)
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
