import AudioToolbox
import CoreAudio
import Foundation

// An app at 100% has no tap at all, so its audio path is untouched. An output without volume control
// gets one system-wide tap, only while it is the default output and below 100%.
final class Mixer {
    static let maxGain: Float = 1.5
    static let volumeSteps: Float = 16
    private static let fineStepsPerStep: Float = 4
    private static let gridTolerance: Float = 0.01
    private static let outputTapReleaseDelay: Double = 2
    private static let rescanDelay = 0.1

    // A cubic taper makes sliders and keys feel like a real volume control (as in PipeWire).
    static func taper(_ position: Float) -> Float { position * position * position }

    struct Output {
        let device: AudioObjectID
        let uid: String
        let name: String
    }

    struct Volume {
        let value: Float
        let muted: Bool
    }

    private(set) var apps: [AudioApp] = []
    private(set) var output: Output?
    var onOutputChange: (() -> Void)?

    private var taps: [String: AppTap] = [:]
    private var outputTap: AppTap? {
        didSet { updateExclusions() }
    }
    private var outputSettle: DispatchWorkItem?
    private var deviceListeners: [AudioObjectID: HAL.Listener] = [:]
    private var gains: [String: Float]
    private var unmuted: [String: Float] = [:]
    private var volumesByDeviceUID: [String: Float]
    private var muted: Set<String>
    private var listeners: [HAL.Listener] = []
    private var rescanQueued = false
    private let defaultsKey = "gains", volumesKey = "outputVolumes", mutedKey = "mutedOutputs"

    init() {
        let defaults = UserDefaults.standard
        gains = (defaults.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]).mapValues { Float($0) }
        volumesByDeviceUID = (defaults.dictionary(forKey: volumesKey) as? [String: Double] ?? [:]).mapValues { Float($0) }
        muted = Set(defaults.stringArray(forKey: mutedKey) ?? [])
        rescan()
        refreshOutput()
        listeners = [
            HAL.listen(HAL.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.queueRescan() },
            HAL.listen(HAL.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                self?.reattachAll()
                self?.refreshOutput()
            },
        ]
    }

    func gain(for key: String) -> Float { gains[key] ?? 1 }

    func setGain(_ value: Float, for key: String) {
        let value = min(max(value, 0), Self.maxGain)
        gains[key] = value == 1 ? nil : value
        if let tap = taps[key] {
            tap.setGain(Self.taper(value) * outputGain)
        } else if value != 1, let app = apps.first(where: { $0.key == key }) {
            startTap(for: app, gain: value)
        }
    }

    func toggleMute(_ key: String) {
        let current = gain(for: key)
        if current > 0 {
            unmuted[key] = current
            setGain(0, for: key)
        } else {
            setGain(unmuted.removeValue(forKey: key) ?? 1, for: key)
        }
    }

    var outputVolume: Float { output.map { volumesByDeviceUID[$0.uid] ?? 1 } ?? 1 }
    var outputMuted: Bool { output.map { muted.contains($0.uid) } ?? false }

    func setOutputVolume(_ value: Float) {
        guard let output else { return }
        let value = min(max(value, 0), 1)
        volumesByDeviceUID[output.uid] = value == 1 ? nil : value
        muted.remove(output.uid)
        applyOutput()
    }

    // Snaps to the HUD's chiclet grid like the system volume does.
    static func step(_ value: Float, up: Bool, fine: Bool) -> Float {
        let steps = fine ? volumeSteps * fineStepsPerStep : volumeSteps
        let position = value * steps
        let next = up ? (position + gridTolerance).rounded(.down) + 1 : (position - gridTolerance).rounded(.up) - 1
        return min(max(next / steps, 0), 1)
    }

    var volume: Volume {
        if output != nil { return Volume(value: outputVolume, muted: outputMuted) }
        let device = HAL.defaultOutputDevice, scope = kAudioObjectPropertyScopeOutput
        return Volume(value: HAL.value(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0), scope),
                      muted: HAL.value(device, kAudioDevicePropertyMute, UInt32(0), scope) != 0)
    }

    func stepVolume(up: Bool, fine: Bool) {
        guard output == nil else { return setOutputVolume(Self.step(outputVolume, up: up, fine: fine)) }
        let device = HAL.defaultOutputDevice, scope = kAudioObjectPropertyScopeOutput
        HAL.set(device, kAudioDevicePropertyMute, scope, UInt32(0))
        HAL.set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope,
                Float32(Self.step(volume.value, up: up, fine: fine)))
    }

    func toggleVolumeMute() {
        guard output == nil else { return toggleOutputMute() }
        HAL.set(HAL.defaultOutputDevice, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, UInt32(volume.muted ? 0 : 1))
    }

    func toggleOutputMute() {
        guard let output else { return }
        if muted.remove(output.uid) == nil { muted.insert(output.uid) }
        applyOutput()
    }

    func resetAll() {
        gains.removeAll()
        unmuted.removeAll()
        taps.removeAll()
        updateExclusions()
        save()
    }

    func settle() {
        for key in taps.keys where gains[key] == nil { taps[key] = nil }
        updateExclusions()
        save()
    }

    func rescan() {
        apps = AudioApps.scan()
        let live = Dictionary(uniqueKeysWithValues: apps.map { ($0.key, $0) })
        for (key, tap) in taps {
            if let app = live[key] { tap.setObjects(app.objects) } else { taps[key] = nil }
        }
        for app in apps where taps[app.key] == nil {
            if let gain = gains[app.key] { startTap(for: app, gain: gain) }
        }
        updateExclusions()
    }

    func shutdown() {
        save()
        taps.removeAll()
        outputTap = nil
    }

    private var outputGain: Float {
        if output == nil { return 1 }
        if outputMuted { return 0 }
        return Self.taper(outputVolume)
    }

    private func refreshOutput() {
        let device = HAL.defaultOutputDevice
        let previous = output?.device
        output = HAL.hasVolume(device) ? nil : Output(
            device: device,
            uid: HAL.string(device, kAudioDevicePropertyDeviceUID) ?? "\(device)",
            name: HAL.string(device, kAudioObjectPropertyName) ?? "Output")
        if output?.device != previous { outputTap = nil }
        applyOutput()
        onOutputChange?()
    }

    private func applyOutput() {
        let gain = outputGain
        for (key, tap) in taps { tap.setGain(Self.taper(self.gain(for: key)) * gain) }
        outputSettle?.cancel()
        save()
        guard let output else { return }
        if gain < 1 {
            if outputTap == nil { startOutputTap(on: output) }
            outputTap?.setGain(gain)
        } else if outputTap != nil {
            let work = DispatchWorkItem { [weak self] in self?.outputTap = nil }
            outputSettle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.outputTapReleaseDelay, execute: work)
        }
    }

    private func startOutputTap(on output: Output) {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.name = "Mixer – \(output.name)"
        guard let tap = AppTap(description: description, gain: outputGain), tap.attach(to: output.device) else {
            NSLog("Mixer: could not set up software volume for \(output.name)")
            return
        }
        outputTap = tap
    }

    // deviceUID doesn't scope a global tap, so apps playing to another device are excluded here,
    // along with Mixer's own playback and apps already scaled by their own tap.
    private var excluded: [AudioObjectID] {
        let tapped = Set(apps.filter { taps[$0.key] != nil }.flatMap(\.objects))
        return [HAL.ownProcess] + apps.flatMap(\.objects).filter { object in
            tapped.contains(object) || HAL.objects(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
                .contains { $0 != output?.device }
        }
    }

    private func updateExclusions() {
        guard let outputTap else { return deviceListeners.removeAll() }
        outputTap.setObjects(excluded)
        deviceListeners = Dictionary(uniqueKeysWithValues: apps.flatMap(\.objects).map { object in
            (object, deviceListeners[object]
                ?? HAL.listen(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput) { [weak self] in
                    self?.queueRescan()
                })
        })
    }

    private func startTap(for app: AudioApp, gain: Float) {
        guard let tap = AppTap(objects: app.objects, name: app.name, gain: Self.taper(gain) * outputGain) else {
            NSLog("Mixer: could not create tap for \(app.name)")
            return
        }
        guard tap.attach(to: HAL.defaultOutputDevice) else {
            NSLog("Mixer: could not route \(app.name) to the output device")
            return
        }
        taps[app.key] = tap
        updateExclusions()
    }

    private func reattachAll() {
        let device = HAL.defaultOutputDevice
        for tap in taps.values { tap.attach(to: device) }
    }

    // Process lists change in bursts: a browser tab spawns several helpers.
    private func queueRescan() {
        guard !rescanQueued else { return }
        rescanQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rescanDelay) { [weak self] in
            self?.rescanQueued = false
            self?.rescan()
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(gains.mapValues { Double($0) }, forKey: defaultsKey)
        defaults.set(volumesByDeviceUID.mapValues { Double($0) }, forKey: volumesKey)
        defaults.set(muted.sorted(), forKey: mutedKey)
    }
}
