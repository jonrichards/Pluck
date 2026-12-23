import Foundation

/// Lock-free single-producer, single-consumer (SPSC) ring buffer for low-latency audio streaming.
///
/// - Thread-safety invariant:
///   - `write(from:count:)` and `recordInputMetrics(rms:peak:)` may only be called by the single producer thread (input IOProc).
///   - `read(into:count:bufferSize:)` may only be called by the single consumer thread (`AVAudioSourceNode` render block).
///   - `reset(prefillFrames:)` may only be called when both producer and consumer audio units are stopped.
final class AudioRingBuffer: @unchecked Sendable {
    let capacity: Int
    private let mask: Int64
    private let buffer: UnsafeMutablePointer<Float>
    private let wPtr: UnsafeMutablePointer<PluckAtomicInt64>
    private let rPtr: UnsafeMutablePointer<PluckAtomicInt64>
    private let inputRMSBits: UnsafeMutablePointer<PluckAtomicUInt32>
    private let inputPeakBits: UnsafeMutablePointer<PluckAtomicUInt32>
    private let outputRMSBits: UnsafeMutablePointer<PluckAtomicUInt32>
    private let outputPeakBits: UnsafeMutablePointer<PluckAtomicUInt32>
    private let activeBufferSize: UnsafeMutablePointer<PluckAtomicUInt32>

    /// Enables adaptive clock-drift skipping with linear crossfading.
    var driftProtectionEnabled: Bool = true

    init(capacity: Int = 16384, initialBufferSize: UInt32 = 128) {
        var cap = 2
        while cap < capacity { cap *= 2 }
        self.capacity = cap
        self.mask = Int64(cap - 1)

        self.buffer = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        self.buffer.initialize(repeating: 0, count: cap)

        self.wPtr = UnsafeMutablePointer<PluckAtomicInt64>.allocate(capacity: 1)
        self.rPtr = UnsafeMutablePointer<PluckAtomicInt64>.allocate(capacity: 1)
        pluck_atomic_i64_init(self.wPtr, 0)
        pluck_atomic_i64_init(self.rPtr, 0)

        self.inputRMSBits = UnsafeMutablePointer<PluckAtomicUInt32>.allocate(capacity: 1)
        self.inputPeakBits = UnsafeMutablePointer<PluckAtomicUInt32>.allocate(capacity: 1)
        self.outputRMSBits = UnsafeMutablePointer<PluckAtomicUInt32>.allocate(capacity: 1)
        self.outputPeakBits = UnsafeMutablePointer<PluckAtomicUInt32>.allocate(capacity: 1)
        self.activeBufferSize = UnsafeMutablePointer<PluckAtomicUInt32>.allocate(capacity: 1)
        pluck_atomic_u32_init(self.inputRMSBits, 0)
        pluck_atomic_u32_init(self.inputPeakBits, 0)
        pluck_atomic_u32_init(self.outputRMSBits, 0)
        pluck_atomic_u32_init(self.outputPeakBits, 0)
        pluck_atomic_u32_init(self.activeBufferSize, max(32, initialBufferSize))
    }

    deinit {
        buffer.deallocate()
        wPtr.deallocate()
        rPtr.deallocate()
        inputRMSBits.deallocate()
        inputPeakBits.deallocate()
        outputRMSBits.deallocate()
        outputPeakBits.deallocate()
        activeBufferSize.deallocate()
    }

    /// Resets read/write pointers and clears buffer storage.
    /// Must only be called when both producer and consumer audio streams are stopped.
    func reset(prefillFrames: Int = 0) {
        let clampedPrefill = max(0, min(capacity / 2, prefillFrames))
        buffer.initialize(repeating: 0, count: capacity)
        pluck_atomic_i64_store_release(rPtr, 0)
        pluck_atomic_i64_store_release(wPtr, Int64(clampedPrefill))
        pluck_atomic_u32_store_relaxed(inputRMSBits, 0)
        pluck_atomic_u32_store_relaxed(inputPeakBits, 0)
        pluck_atomic_u32_store_relaxed(outputRMSBits, 0)
        pluck_atomic_u32_store_relaxed(outputPeakBits, 0)
    }

    /// Sets the target buffer size and refills the latency cushion for a stream that is about to start.
    /// Must only be called when both producer and consumer audio streams are stopped.
    func prepareForStart(bufferSize: UInt32) {
        setTargetBufferSize(bufferSize)
        reset(prefillFrames: Self.targetLatencyFrames(for: bufferSize))
    }

    /// Updates the active hardware buffer frame size used to compute drift thresholds.
    func setTargetBufferSize(_ size: UInt32) {
        pluck_atomic_u32_store_relaxed(activeBufferSize, max(32, size))
    }

    /// Returns the current target buffer frame size.
    func targetBufferSize() -> UInt32 {
        return pluck_atomic_u32_load_relaxed(activeBufferSize)
    }

    /// Computes the target prefill/latency cushion in frames for a given hardware buffer size.
    static func targetLatencyFrames(for bufferSize: UInt32) -> Int {
        return max(512, Int(bufferSize) * 2)
    }

    /// Records input RMS and peak amplitude atomically from the real-time input thread (zero ARC).
    func recordInputMetrics(rms: Float, peak: Float) {
        pluck_atomic_u32_store_relaxed(inputRMSBits, rms.bitPattern)
        let prevPeak = Float(bitPattern: pluck_atomic_u32_load_relaxed(inputPeakBits))
        if peak > prevPeak {
            pluck_atomic_u32_store_relaxed(inputPeakBits, peak.bitPattern)
        }
    }

    /// Reads the latest input RMS and atomically resets the held peak for the UI meter timer.
    func consumeInputMetrics() -> (rms: Float, peak: Float) {
        let rms = Float(bitPattern: pluck_atomic_u32_load_relaxed(inputRMSBits))
        let peak = Float(bitPattern: pluck_atomic_u32_exchange_relaxed(inputPeakBits, 0))
        return (rms, peak)
    }

    /// Records output RMS and peak amplitude atomically from the mixer tap thread.
    func recordOutputMetrics(rms: Float, peak: Float) {
        pluck_atomic_u32_store_relaxed(outputRMSBits, rms.bitPattern)
        let prevPeak = Float(bitPattern: pluck_atomic_u32_load_relaxed(outputPeakBits))
        if peak > prevPeak {
            pluck_atomic_u32_store_relaxed(outputPeakBits, peak.bitPattern)
        }
    }

    /// Reads the latest output RMS and atomically resets the held peak for the UI meter timer.
    func consumeOutputMetrics() -> (rms: Float, peak: Float) {
        let rms = Float(bitPattern: pluck_atomic_u32_load_relaxed(outputRMSBits))
        let peak = Float(bitPattern: pluck_atomic_u32_exchange_relaxed(outputPeakBits, 0))
        return (rms, peak)
    }

    func availableToRead() -> Int {
        let w = pluck_atomic_i64_load_acquire(wPtr)
        let r = pluck_atomic_i64_load_acquire(rPtr)
        return max(0, min(capacity, Int(w - r)))
    }

    @discardableResult
    func write(from ptr: UnsafePointer<Float>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let w = pluck_atomic_i64_load_relaxed(wPtr)
        let r = pluck_atomic_i64_load_acquire(rPtr)
        let freeSpace = capacity - Int(w - r)
        guard freeSpace > 0 else { return 0 }

        let toWrite = min(count, freeSpace)
        for i in 0..<toWrite {
            let idx = Int((w + Int64(i)) & mask)
            buffer[idx] = ptr[i]
        }
        pluck_atomic_i64_store_release(wPtr, w + Int64(toWrite))
        return toWrite
    }

    /// Reads `count` frames into `ptr` from the consumer thread, zero-padding on underrun.
    /// Returns the number of non-zero-padded frames actually read from the ring buffer.
    @discardableResult
    func read(into ptr: UnsafeMutablePointer<Float>, count: Int, bufferSize: UInt32? = nil) -> Int {
        guard count > 0 else { return 0 }

        let r = pluck_atomic_i64_load_relaxed(rPtr)
        let w = pluck_atomic_i64_load_acquire(wPtr)
        let avail = Int(w - r)

        let effectiveBufSize = bufferSize ?? pluck_atomic_u32_load_relaxed(activeBufferSize)
        let targetLatency = Self.targetLatencyFrames(for: effectiveBufSize)
        let maxLatency = max(2048, Int(effectiveBufSize) * 4)

        if driftProtectionEnabled && avail > maxLatency {
            let desiredWindow = max(targetLatency, count)
            let newR = w - Int64(desiredWindow)
            let fadeLen = min(count, 64)

            for i in 0..<fadeLen {
                let alpha = Float(i) / Float(fadeLen)
                let oldSample = buffer[Int((r + Int64(i)) & mask)]
                let newSample = buffer[Int((newR + Int64(i)) & mask)]
                ptr[i] = oldSample * (1.0 - alpha) + newSample * alpha
            }
            for i in fadeLen..<count {
                ptr[i] = buffer[Int((newR + Int64(i)) & mask)]
            }
            pluck_atomic_i64_store_release(rPtr, newR + Int64(count))
            return count
        }

        let validAvail = max(0, avail)
        let toRead = min(validAvail, count)

        for i in 0..<toRead {
            let idx = Int((r + Int64(i)) & mask)
            ptr[i] = buffer[idx]
        }

        if toRead > 0 {
            pluck_atomic_i64_store_release(rPtr, r + Int64(toRead))
        }

        if toRead < count {
            for i in toRead..<count {
                ptr[i] = 0.0
            }
        }
        return toRead
    }
}
