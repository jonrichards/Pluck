import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Accelerate

/// Dedicated CoreAudio HAL input capturer running on its own independent AUHAL stream.
///
/// - Lifetime invariant: `deinit` stops and disposes the underlying `AudioUnit` before
///   deallocating `sampleBuffer`, ensuring the `Unmanaged.passUnretained(self)` render
///   callback never outlives `self`.
final class AudioInputCapturer {
    private var unit: AudioUnit?
    private let ringBuffer: AudioRingBuffer

    private var bufferList: AudioBufferList
    private let sampleBuffer: UnsafeMutablePointer<Float>
    private let maxFrames: UInt32 = 4096

    // Optional pre-allocated converter for hardware-locked sample-rate mismatches.
    private let converter: AVAudioConverter?
    private let srcPCMBuffer: AVAudioPCMBuffer?
    private let dstPCMBuffer: AVAudioPCMBuffer?

    init(
        deviceID: AudioDeviceID,
        inputChannel: Int,
        captureSampleRate: Float64,
        targetSampleRate: Float64,
        bufferSize: UInt32,
        ringBuffer: AudioRingBuffer
    ) throws {
        self.ringBuffer = ringBuffer

        self.sampleBuffer = UnsafeMutablePointer<Float>.allocate(capacity: Int(maxFrames))
        self.sampleBuffer.initialize(repeating: 0.0, count: Int(maxFrames))
        self.bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: maxFrames * UInt32(MemoryLayout<Float>.size),
                mData: sampleBuffer
            )
        )

        if abs(captureSampleRate - targetSampleRate) > 1.0 {
            guard let inFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: captureSampleRate,
                channels: 1,
                interleaved: false
            ),
            let outFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate,
                channels: 1,
                interleaved: false
            ),
            let conv = AVAudioConverter(from: inFormat, to: outFormat) else {
                throw NSError(
                    domain: "AudioInputCapturer",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Sample rate mismatch: Input locked at \(Int(captureSampleRate)) Hz vs Output \(Int(targetSampleRate)) Hz."]
                )
            }
            let ratio = targetSampleRate / captureSampleRate
            let dstCapacity = UInt32(ceil(Double(maxFrames) * ratio)) + 64
            guard let srcBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: maxFrames),
                  let dstBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: dstCapacity) else {
                throw NSError(
                    domain: "AudioInputCapturer",
                    code: -3,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to allocate sample-rate conversion buffers."]
                )
            }
            self.converter = conv
            self.srcPCMBuffer = srcBuf
            self.dstPCMBuffer = dstBuf
        } else {
            self.converter = nil
            self.srcPCMBuffer = nil
            self.dstPCMBuffer = nil
        }

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw NSError(domain: "AudioInputCapturer", code: -1, userInfo: [NSLocalizedDescriptionKey: "HALOutput component not found"])
        }

        var createdUnit: AudioUnit?
        var status = AudioComponentInstanceNew(comp, &createdUnit)
        guard let unit = createdUnit, status == noErr else {
            throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to create AudioComponentInstance (\(status))"])
        }
        self.unit = unit

        do {
            // 1. Enable input (bus 1)
            var enableIO: UInt32 = 1
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO, UInt32(MemoryLayout<UInt32>.size))
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to enable input IO (\(status))"])
            }

            // 2. Disable output (bus 0)
            enableIO = 0
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &enableIO, UInt32(MemoryLayout<UInt32>.size))
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to disable output IO (\(status))"])
            }

            // 3. Set input device
            var devID = deviceID
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &devID, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to set input device (\(status))"])
            }

            // 4. Set stream format (bus 1 output scope)
            var streamDesc = AudioStreamBasicDescription(
                mSampleRate: captureSampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &streamDesc, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to set stream format (\(status))"])
            }

            // 5. Set channel map (TN2091: Output scope, element 1)
            var channelMap = [Int32(inputChannel)]
            let channelMapSize = UInt32(MemoryLayout<Int32>.size * channelMap.count)
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, &channelMap, channelMapSize)
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to set input channel map (\(status))"])
            }

            // 6. Set maximum frames per slice before initialization (best effort on AUHAL)
            var maxSlice = maxFrames
            _ = AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxSlice, UInt32(MemoryLayout<UInt32>.size))

            // 7. Set requested buffer size (best effort; hardware may clamp)
            var bufSize = bufferSize
            _ = AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &bufSize, UInt32(MemoryLayout<UInt32>.size))

            // 8. Set input callback
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            var callbackStruct = AURenderCallbackStruct(
                inputProc: { (inRefCon, ioActionFlags, inTimeStamp, _, inNumberFrames, _) -> OSStatus in
                    let capturer = Unmanaged<AudioInputCapturer>.fromOpaque(inRefCon).takeUnretainedValue()
                    return capturer.renderCallback(ioActionFlags: ioActionFlags, inTimeStamp: inTimeStamp, inNumberFrames: inNumberFrames)
                },
                inputProcRefCon: selfPtr
            )
            status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &callbackStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to set input callback (\(status))"])
            }

            // 9. Initialize
            status = AudioUnitInitialize(unit)
            guard status == noErr else {
                throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to initialize AudioUnit (\(status))"])
            }
        } catch {
            AudioComponentInstanceDispose(unit)
            self.unit = nil
            throw error
        }
    }

    deinit {
        stop()
        if let u = unit {
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
        }
        sampleBuffer.deallocate()
    }

    func start() throws {
        guard let u = unit else { return }
        let status = AudioOutputUnitStart(u)
        guard status == noErr else {
            throw NSError(domain: "AudioInputCapturer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "AudioOutputUnitStart failed (\(status))"])
        }
    }

    func stop() {
        guard let u = unit else { return }
        AudioOutputUnitStop(u)
    }

    private func renderCallback(
        ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        inTimeStamp: UnsafePointer<AudioTimeStamp>,
        inNumberFrames: UInt32
    ) -> OSStatus {
        guard let u = unit else { return noErr }
        guard inNumberFrames <= maxFrames else {
            return kAudioUnitErr_TooManyFramesToProcess
        }

        bufferList.mBuffers.mDataByteSize = inNumberFrames * UInt32(MemoryLayout<Float>.size)

        let err = AudioUnitRender(u, ioActionFlags, inTimeStamp, 1, inNumberFrames, &bufferList)
        guard err == noErr else { return err }

        if let converter = converter,
           let srcBuf = srcPCMBuffer,
           let dstBuf = dstPCMBuffer,
           let srcData = srcBuf.floatChannelData?[0],
           let dstData = dstBuf.floatChannelData?[0] {
            srcData.update(from: sampleBuffer, count: Int(inNumberFrames))
            srcBuf.frameLength = inNumberFrames
            dstBuf.frameLength = dstBuf.frameCapacity

            // Safe because convert() calls the input block synchronously here; pre-macOS 27 SDKs declare it @Sendable.
            nonisolated(unsafe) var didProvide = false
            nonisolated(unsafe) let source = srcBuf
            var convError: NSError?
            let convStatus = converter.convert(to: dstBuf, error: &convError) { _, outStatus in
                if didProvide {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvide = true
                outStatus.pointee = .haveData
                return source
            }
            if convStatus == .haveData || convStatus == .inputRanDry {
                ringBuffer.write(from: dstData, count: Int(dstBuf.frameLength))
            }
        } else {
            ringBuffer.write(from: sampleBuffer, count: Int(inNumberFrames))
        }

        var rms: Float = 0.0
        var peak: Float = 0.0
        vDSP_rmsqv(sampleBuffer, 1, &rms, vDSP_Length(inNumberFrames))
        vDSP_maxmgv(sampleBuffer, 1, &peak, vDSP_Length(inNumberFrames))
        ringBuffer.recordInputMetrics(rms: rms, peak: peak)

        return noErr
    }
}
