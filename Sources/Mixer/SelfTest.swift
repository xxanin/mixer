import CoreAudio
import Foundation

enum SelfTest {
    private static let toneSeconds = 4
    private static let appearancePolls = 40
    private static let appearancePollMicroseconds: UInt32 = 50_000
    private static let gainSettleMicroseconds: UInt32 = 300_000
    private static let meterMicroseconds: UInt32 = 500_000

    static func run() {
        checkRender()
        let output = HAL.defaultOutputDevice
        print("output device:", HAL.string(output, kAudioObjectPropertyName) ?? "?", "(\(output))",
              HAL.hasVolume(output) ? "with volume control" : "without volume control (software volume)")
        for app in AudioApps.scan() {
            print(app.isPlaying ? "▶" : " ", app.name, "–", app.key, "objects:", app.objects)
        }

        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [writeTone(seconds: toneSeconds), "-v", "0.01"]
        try? player.run()
        defer { player.terminate() }

        var target: AudioApp?
        for _ in 0..<appearancePolls where target == nil {
            usleep(appearancePollMicroseconds)
            target = AudioApps.scan().first { $0.name == "afplay" && $0.isPlaying }
        }
        guard let target else { return fail("afplay never showed up as a playing audio process") }
        print("afplay found:", target.objects)

        guard let tap = AppTap(objects: target.objects, name: target.name, gain: 0.5) else {
            return fail("AudioHardwareCreateProcessTap failed")
        }
        guard tap.attach(to: output) else { return fail("aggregate device / IOProc failed") }
        let running: UInt32 = HAL.value(output, kAudioDevicePropertyDeviceIsRunningSomewhere, 0)
        print("tap attached, output running:", running != 0)
        measure(target)
        tap.setGain(0)
        usleep(gainSettleMicroseconds)
        tap.detach()
        checkOutputTap(output, sparing: target)
        print("selftest OK")
    }

    // Unity gain, so nothing audibly changes.
    private static func checkOutputTap(_ output: AudioObjectID, sparing app: AudioApp) {
        guard HAL.ownProcess != kAudioObjectUnknown else { return fail("no process object for Mixer itself") }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [HAL.ownProcess])
        description.name = "Mixer – selftest output"
        guard let tap = AppTap(description: description, gain: 1) else { return fail("system-wide tap failed") }
        guard tap.attach(to: output) else { return fail("system-wide tap: aggregate device / IOProc failed") }
        print("system-wide tap attached, excluding Mixer (\(HAL.ownProcess))")
        measure(app)
        tap.detach()
    }

    // `--hud [classic] volume|muted|b<brightness>|k<keyboard> ...`, timed for comparison with screen
    // recordings of the system HUD: the first step waits out launch noise.
    private static let hudFirstStepDelay = 0.5
    private static let hudStepInterval = 0.8
    private static let hudLinger: TimeInterval = 2
    private static let hudStartVolume: Float = 0.4375
    private static let hudDefaultLevel: Float = 0.5

    static func hud(_ arguments: [String]) {
        let hud = VolumeHUD()
        if arguments.first == "classic" { hud.style = .classic }
        RunLoop.main.run(until: Date().addingTimeInterval(hudFirstStepDelay))
        var volume = hudStartVolume
        for (index, step) in arguments.drop(while: { $0 == "classic" }).enumerated() {
            if index > 0 { RunLoop.main.run(until: Date().addingTimeInterval(hudStepInterval)) }
            if step.hasPrefix("b") { hud.show(Float(step.dropFirst()) ?? hudDefaultLevel, kind: .brightness); continue }
            if step.hasPrefix("k") { hud.show(Float(step.dropFirst()) ?? hudDefaultLevel, kind: .keyboard); continue }
            volume = Float(step) ?? volume
            hud.show(volume, muted: step == "muted")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(hudLinger))
    }

    private static func checkRender() {
        let frames = 64
        let gain = UnsafeMutablePointer<Float32>.allocate(capacity: 1)
        gain.pointee = 0.5
        let render = AppTap.render(gain, skip: 0)
        var input = [Float32](repeating: 0, count: frames * 2)
        for frame in 0..<frames { input[2 * frame] = 1; input[2 * frame + 1] = -1 }
        var interleaved = [Float32](repeating: 9, count: frames * 2)
        var left = [Float32](repeating: 9, count: frames), right = left

        struct OutputBuffer {
            let data: UnsafeMutablePointer<Float32>
            let channels: Int
        }

        func call(_ outs: [OutputBuffer]) {
            input.withUnsafeMutableBufferPointer { inBuf in
                let inList = AudioBufferList.allocate(maximumBuffers: 1)
                inList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 8), mData: inBuf.baseAddress)
                let outList = AudioBufferList.allocate(maximumBuffers: outs.count)
                for (index, out) in outs.enumerated() {
                    outList[index] = AudioBuffer(mNumberChannels: UInt32(out.channels),
                                                 mDataByteSize: UInt32(frames * 4 * out.channels), mData: out.data)
                }
                var time = AudioTimeStamp()
                render(&time, inList.unsafePointer, &time, outList.unsafeMutablePointer, &time)
                free(inList.unsafeMutablePointer); free(outList.unsafeMutablePointer)
            }
        }
        interleaved.withUnsafeMutableBufferPointer { call([OutputBuffer(data: $0.baseAddress!, channels: 2)]) }
        guard interleaved.enumerated().allSatisfy({ $0.element == ($0.offset % 2 == 0 ? 0.5 : -0.5) }) else {
            return fail("render: interleaved output wrong \(interleaved.prefix(4))")
        }
        // Ramps 0.5 to 1 over the next buffer.
        gain.pointee = 1
        left.withUnsafeMutableBufferPointer { leftBuffer in right.withUnsafeMutableBufferPointer { rightBuffer in
            call([OutputBuffer(data: leftBuffer.baseAddress!, channels: 1),
                  OutputBuffer(data: rightBuffer.baseAddress!, channels: 1)])
        } }
        guard left[0] == 0.5, left[frames - 1] > 0.99, left[frames - 1] <= 1, right[0] == -0.5,
              zip(left, left.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return fail("render: split output / ramp wrong \(left.prefix(3)) \(left.suffix(2)) \(right.prefix(2))")
        }
        print("render OK")
    }

    // Samples are all zero without System Audio Recording permission.
    private static func measure(_ app: AudioApp) {
        let description = CATapDescription(stereoMixdownOfProcesses: app.objects)
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(0), aggregate = AudioObjectID(0)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return fail("meter tap") }
        defer { AudioHardwareDestroyProcessTap(tap) }
        let config: [String: Any] = [
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate) == noErr else { return fail("meter aggregate") }
        defer { AudioHardwareDestroyAggregateDevice(aggregate) }
        let peak = UnsafeMutablePointer<Float32>.allocate(capacity: 1)
        peak.pointee = 0
        let callbacks = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        callbacks.pointee = 0
        var proc: AudioDeviceIOProcID?
        AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { _, inData, _, _, _ in
            callbacks.pointee += 1
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)) {
                guard let data = buffer.mData else { continue }
                let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float32.self),
                                                  count: Int(buffer.mDataByteSize) / 4)
                for sample in samples { peak.pointee = max(peak.pointee, abs(sample)) }
            }
        }
        AudioDeviceStart(aggregate, proc)
        usleep(meterMicroseconds)
        AudioDeviceStop(aggregate, proc)
        AudioDeviceDestroyIOProcID(aggregate, proc!)
        print("meter: \(callbacks.pointee) callbacks, peak \(peak.pointee)",
              peak.pointee > 0 ? "(audio flowing)" : "(silent: no System Audio Recording permission for this host?)")
    }

    private static let toneFrequency: Double = 440
    private static let toneAmplitude: Double = 3000

    private static func writeTone(seconds: Int) -> String {
        let rate = 44_100, count = rate * seconds
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(count * 2))
        for sample in 0..<count { put(Int16(sin(Double(sample) * 2 * .pi * toneFrequency / Double(rate)) * toneAmplitude)) }
        let path = NSTemporaryDirectory() + "mixer-selftest.wav"
        FileManager.default.createFile(atPath: path, contents: data)
        return path
    }

    private static func fail(_ message: String) {
        print("selftest FAILED:", message)
        exit(1)
    }
}
