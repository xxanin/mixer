import CoreAudio
import Foundation

// A process tap (muting the app's normal output while read) feeds a private aggregate device
// whose IOProc writes the scaled signal to the real output.
final class AppTap {
    private static let bytesPerSample = 4

    private var description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    // Written by the UI, read by the IO thread; aligned 32-bit loads and stores are atomic.
    private let gain = UnsafeMutablePointer<Float32>.allocate(capacity: 1)

    convenience init?(objects: [AudioObjectID], name: String, gain initial: Float) {
        let description = CATapDescription(stereoMixdownOfProcesses: objects)
        description.name = "Mixer – \(name)"
        self.init(description: description, gain: initial)
    }

    init?(description: CATapDescription, gain initial: Float) {
        gain.initialize(to: initial)
        self.description = description
        description.uuid = UUID()
        description.isPrivate = true
        // If Mixer stops reading, the app is audible again.
        description.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else {
            gain.deallocate()
            return nil
        }
    }

    deinit {
        detach()
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        gain.deallocate()
    }

    func setGain(_ value: Float) { gain.pointee = value }

    func setObjects(_ objects: [AudioObjectID]) {
        guard objects != description.processes else { return }
        description.processes = objects
        var addr = HAL.address(kAudioTapPropertyDescription)
        var ref = Unmanaged.passUnretained(description)
        AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &ref)
    }

    @discardableResult
    func attach(to device: AudioObjectID) -> Bool {
        detach()
        guard let outputUID = HAL.string(device, kAudioDevicePropertyDeviceUID) else { return false }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregateID) == noErr else {
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            return false
        }
        // The output device's own input streams (e.g. a headset mic) come before the tap's.
        let deviceInputBuffers = HAL.bufferCount(device, kAudioObjectPropertyScopeInput)
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil,
                                                 Self.render(gain, skip: deviceInputBuffers)) == noErr,
              AudioDeviceStart(aggregateID, procID) == noErr else {
            detach()
            return false
        }
        return true
    }

    func detach() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            self.procID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // Real-time callback: no allocation, locks or ObjC/ARC traffic.
    static func render(_ target: UnsafeMutablePointer<Float32>, skip: Int) -> AudioDeviceIOBlock {
        var current = target.pointee
        let bytesPerSample = Self.bytesPerSample
        return { _, inData, _, outData, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let outputs = UnsafeMutableAudioBufferListPointer(outData)

            var left: UnsafeMutablePointer<Float32>?, right: UnsafeMutablePointer<Float32>?
            var leftStride = 0, rightStride = 0, outFrames = Int.max
            for buffer in outputs {
                guard let data = buffer.mData else { continue }
                memset(data, 0, Int(buffer.mDataByteSize))
                let channels = Int(buffer.mNumberChannels)
                guard channels > 0 else { continue }
                let base = data.assumingMemoryBound(to: Float32.self)
                outFrames = min(outFrames, Int(buffer.mDataByteSize) / (bytesPerSample * channels))
                for channel in 0..<min(channels, 2) {
                    if left == nil {
                        left = base + channel; leftStride = channels
                    } else if right == nil {
                        right = base + channel; rightStride = channels
                    }
                }
            }

            var tapLeft: UnsafeMutablePointer<Float32>?, tapRight: UnsafeMutablePointer<Float32>?
            var tapLeftStride = 0, tapRightStride = 0, inFrames = Int.max
            if inputs.count > skip {
                for index in skip..<inputs.count where tapRight == nil {
                    let buffer = inputs[index]
                    let channels = Int(buffer.mNumberChannels)
                    guard let data = buffer.mData, channels > 0 else { continue }
                    let base = data.assumingMemoryBound(to: Float32.self)
                    inFrames = min(inFrames, Int(buffer.mDataByteSize) / (bytesPerSample * channels))
                    for channel in 0..<min(channels, 2) {
                        if tapLeft == nil {
                            tapLeft = base + channel; tapLeftStride = channels
                        } else if tapRight == nil {
                            tapRight = base + channel; tapRightStride = channels
                        }
                    }
                }
            }

            guard let outLeft = left, let inLeft = tapLeft else { return }
            let inRight = tapRight ?? inLeft
            let inRightStride = tapRight == nil ? tapLeftStride : tapRightStride
            let frames = min(outFrames, inFrames)
            guard frames > 0 else { return }

            // A linear ramp to the new gain across the buffer avoids zipper noise.
            let goal = target.pointee
            let step = (goal - current) / Float32(frames)
            var frameGain = current
            if let outRight = right {
                for frame in 0..<frames {
                    outLeft[frame * leftStride] = inLeft[frame * tapLeftStride] * frameGain
                    outRight[frame * rightStride] = inRight[frame * inRightStride] * frameGain
                    frameGain += step
                }
            } else {
                for frame in 0..<frames {
                    outLeft[frame * leftStride] = (inLeft[frame * tapLeftStride] + inRight[frame * inRightStride]) * 0.5 * frameGain
                    frameGain += step
                }
            }
            current = goal
        }
    }
}
