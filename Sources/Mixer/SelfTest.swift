import CoreAudio
import Foundation

/// Headless checks: `Mixer --selftest` lists audio apps; it also plays a sound
/// with afplay, routes it through an AppTap and verifies the plumbing.
enum SelfTest {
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
        player.arguments = [writeTone(seconds: 4), "-v", "0.01"]
        try? player.run()
        defer { player.terminate() }

        var target: AudioApp?
        for _ in 0..<40 where target == nil {
            usleep(50_000)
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
        usleep(300_000)
        tap.detach()
        checkOutputTap(output, sparing: target)
        print("selftest OK")
    }

    /// The software output volume's system-wide tap, at unity gain so nothing
    /// audibly changes: it must leave Mixer itself out and still carry afplay.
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

    /// `--hud [classic] volume|muted|b<brightness>|k<keyboard> ...`: shows the volume banner
    /// (or the classic HUD) 0.5 s after launch and each further step 0.8 s later,
    /// for timed comparison with the system one.
    static func hud(_ arguments: [String]) {
        let hud = VolumeHUD()
        if arguments.first == "classic" { hud.style = .classic }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))  // launch noise out of the way of timed captures
        var volume: Float = 0.4375
        for (i, step) in arguments.drop(while: { $0 == "classic" }).enumerated() {
            if i > 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.8)) }
            if step.hasPrefix("b") { hud.show(Float(step.dropFirst()) ?? 0.5, kind: .brightness); continue }
            if step.hasPrefix("k") { hud.show(Float(step.dropFirst()) ?? 0.5, kind: .keyboard); continue }
            volume = Float(step) ?? volume
            hud.show(volume, muted: step == "muted")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
    }

    /// Feeds synthetic buffers through the render block: stereo interleaved in,
    /// both interleaved and split (non-interleaved) out, plus a gain ramp.
    private static func checkRender() {
        let frames = 64
        let gain = UnsafeMutablePointer<Float32>.allocate(capacity: 1)
        gain.pointee = 0.5
        let render = AppTap.render(gain, skip: 0)
        var input = [Float32](repeating: 0, count: frames * 2)
        for f in 0..<frames { input[2 * f] = 1; input[2 * f + 1] = -1 }
        var outA = [Float32](repeating: 9, count: frames * 2)
        var outL = [Float32](repeating: 9, count: frames), outR = outL

        func call(_ outs: [(UnsafeMutablePointer<Float32>, Int)]) {
            input.withUnsafeMutableBufferPointer { inBuf in
                let inList = AudioBufferList.allocate(maximumBuffers: 1)
                inList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 8), mData: inBuf.baseAddress)
                let outList = AudioBufferList.allocate(maximumBuffers: outs.count)
                for (i, o) in outs.enumerated() {
                    outList[i] = AudioBuffer(mNumberChannels: UInt32(o.1), mDataByteSize: UInt32(frames * 4 * o.1), mData: o.0)
                }
                var time = AudioTimeStamp()
                render(&time, inList.unsafePointer, &time, outList.unsafeMutablePointer, &time)
                free(inList.unsafeMutablePointer); free(outList.unsafeMutablePointer)
            }
        }
        outA.withUnsafeMutableBufferPointer { call([($0.baseAddress!, 2)]) }
        guard outA.enumerated().allSatisfy({ $0.element == ($0.offset % 2 == 0 ? 0.5 : -0.5) }) else {
            return fail("render: interleaved output wrong \(outA.prefix(4))")
        }
        gain.pointee = 1  // ramps 0.5 → 1 over this buffer
        outL.withUnsafeMutableBufferPointer { l in outR.withUnsafeMutableBufferPointer { r in
            call([(l.baseAddress!, 1), (r.baseAddress!, 1)])
        } }
        guard outL[0] == 0.5, outL[frames - 1] > 0.99, outL[frames - 1] <= 1, outR[0] == -0.5,
              zip(outL, outL.dropFirst()).allSatisfy({ $0 < $1 }) else {
            return fail("render: split output / ramp wrong \(outL.prefix(3)) \(outL.suffix(2)) \(outR.prefix(2))")
        }
        print("render OK")
    }

    /// Reads the app's audio through a separate unmuted tap to confirm samples
    /// actually arrive (they are all zero without System Audio Recording permission).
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
                for s in samples { peak.pointee = max(peak.pointee, abs(s)) }
            }
        }
        AudioDeviceStart(aggregate, proc)
        usleep(500_000)
        AudioDeviceStop(aggregate, proc)
        AudioDeviceDestroyIOProcID(aggregate, proc!)
        print("meter: \(callbacks.pointee) callbacks, peak \(peak.pointee)",
              peak.pointee > 0 ? "(audio flowing)" : "(silent: no System Audio Recording permission for this host?)")
    }

    /// A quiet 440 Hz 16-bit mono WAV in the temp directory.
    private static func writeTone(seconds: Int) -> String {
        let rate = 44_100, count = rate * seconds
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(count * 2))
        for i in 0..<count { put(Int16(sin(Double(i) * 2 * .pi * 440 / Double(rate)) * 3000)) }
        let path = NSTemporaryDirectory() + "mixer-selftest.wav"
        FileManager.default.createFile(atPath: path, contents: data)
        return path
    }

    private static func fail(_ message: String) {
        print("selftest FAILED:", message)
        exit(1)
    }
}
