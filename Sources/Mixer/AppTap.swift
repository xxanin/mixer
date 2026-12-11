import CoreAudio
import Foundation

/// Routes one app's audio through a gain stage: a process tap (which mutes the
/// app's normal output while it is being read) feeding a private aggregate
/// device whose IOProc writes the scaled signal to the real output device.
/// With a system-wide description it does the same for every other process.
final class AppTap {
    private var description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    /// Target gain, written by the UI and read by the IO thread (aligned 32-bit
    /// loads/stores are atomic on Apple silicon and x86).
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
        description.muteBehavior = .mutedWhenTapped  // if we stop reading, the app is audible again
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

    /// Re-targets the tap when the app spawns or loses helper processes (for a
    /// system-wide tap, these are the processes it leaves out).
    func setObjects(_ objects: [AudioObjectID]) {
        guard objects != description.processes else { return }
        description.processes = objects
        var addr = HAL.address(kAudioTapPropertyDescription)
        var ref = Unmanaged.passUnretained(description)
        AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &ref)
    }

    /// Builds the aggregate on `device` and starts audio flowing.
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
        // The output device's own input streams (e.g. a headset mic) precede the tap's.
        let skip = HAL.bufferCount(device, kAudioObjectPropertyScopeInput)
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, Self.render(gain, skip: skip)) == noErr,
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

    /// The real-time render callback. No allocation, locks or ObjC/ARC traffic:
    /// it only captures the gain pointer and a ramp state box.
    static func render(_ target: UnsafeMutablePointer<Float32>, skip: Int) -> AudioDeviceIOBlock {
        var current = target.pointee
        return { _, inData, _, outData, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let outputs = UnsafeMutableAudioBufferListPointer(outData)

            // First two output channels, wherever they live (interleaved or not).
            var o0: UnsafeMutablePointer<Float32>?, o1: UnsafeMutablePointer<Float32>?
            var os0 = 0, os1 = 0, outFrames = Int.max
            for buffer in outputs {
                guard let data = buffer.mData else { continue }
                memset(data, 0, Int(buffer.mDataByteSize))
                let channels = Int(buffer.mNumberChannels)
                guard channels > 0 else { continue }
                let base = data.assumingMemoryBound(to: Float32.self)
                outFrames = min(outFrames, Int(buffer.mDataByteSize) / (4 * channels))
                for c in 0..<min(channels, 2) {
                    if o0 == nil { o0 = base + c; os0 = channels } else if o1 == nil { o1 = base + c; os1 = channels }
                }
            }

            // First two tap channels.
            var i0: UnsafeMutablePointer<Float32>?, i1: UnsafeMutablePointer<Float32>?
            var is0 = 0, is1 = 0, inFrames = Int.max
            if inputs.count > skip {
                for index in skip..<inputs.count where i1 == nil {
                    let buffer = inputs[index]
                    let channels = Int(buffer.mNumberChannels)
                    guard let data = buffer.mData, channels > 0 else { continue }
                    let base = data.assumingMemoryBound(to: Float32.self)
                    inFrames = min(inFrames, Int(buffer.mDataByteSize) / (4 * channels))
                    for c in 0..<min(channels, 2) {
                        if i0 == nil { i0 = base + c; is0 = channels } else if i1 == nil { i1 = base + c; is1 = channels }
                    }
                }
            }

            guard let out0 = o0, let in0 = i0 else { return }
            let in1 = i1 ?? in0, inStride1 = i1 == nil ? is0 : is1
            let frames = min(outFrames, inFrames)
            guard frames > 0 else { return }

            // Linear ramp to the new gain across the buffer avoids zipper noise.
            let goal = target.pointee
            let step = (goal - current) / Float32(frames)
            var g = current
            if let out1 = o1 {
                for f in 0..<frames {
                    out0[f * os0] = in0[f * is0] * g
                    out1[f * os1] = in1[f * inStride1] * g
                    g += step
                }
            } else {
                for f in 0..<frames {
                    out0[f * os0] = (in0[f * is0] + in1[f * inStride1]) * 0.5 * g
                    g += step
                }
            }
            current = goal
        }
    }
}
