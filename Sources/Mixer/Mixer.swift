import AudioToolbox
import CoreAudio
import Foundation

/// Owns per-app gains and the taps that apply them. An app at 100% has no tap at
/// all, so it costs nothing and its audio path is untouched.
///
/// It also stands in for the volume control of an output device that has none
/// (DisplayPort/HDMI audio): one system-wide tap scales everything that isn't
/// already going through an app tap. That tap exists only while such a device
/// is the output and below 100%, so devices with their own volume never pay for it.
final class Mixer {
    static let maxGain: Float = 1.5
    static let volumeSteps: Float = 16  // chiclets in the system volume HUD

    /// Slider position to gain: a cubic taper, so every slider and the keys feel
    /// like a real volume control (and like PipeWire's).
    static func taper(_ position: Float) -> Float { position * position * position }

    struct Output { let device: AudioObjectID; let uid, name: String }

    private(set) var apps: [AudioApp] = []
    /// The default output device while it has no volume control of its own.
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
    private var volumes: [String: Float]  // by device UID
    private var muted: Set<String>
    private var listeners: [HAL.Listener] = []
    private var rescanQueued = false
    private let defaultsKey = "gains", volumesKey = "outputVolumes", mutedKey = "mutedOutputs"

    init() {
        let defaults = UserDefaults.standard
        gains = (defaults.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]).mapValues { Float($0) }
        volumes = (defaults.dictionary(forKey: volumesKey) as? [String: Double] ?? [:]).mapValues { Float($0) }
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

    var outputVolume: Float { output.map { volumes[$0.uid] ?? 1 } ?? 1 }
    var outputMuted: Bool { output.map { muted.contains($0.uid) } ?? false }

    func setOutputVolume(_ value: Float) {
        guard let output else { return }
        let value = min(max(value, 0), 1)
        volumes[output.uid] = value == 1 ? nil : value
        muted.remove(output.uid)
        applyOutput()
    }

    /// A key press: one HUD chiclet, or a quarter of one when `fine`,
    /// snapping to the grid like the system volume does.
    static func step(_ value: Float, up: Bool, fine: Bool) -> Float {
        let steps = fine ? volumeSteps * 4 : volumeSteps
        let position = value * steps
        return min(max((up ? (position + 0.01).rounded(.down) + 1 : (position - 0.01).rounded(.up) - 1) / steps, 0), 1)
    }

    /// The default output's volume: Mixer's own for a device without volume
    /// control, the device's otherwise.
    var volume: (value: Float, muted: Bool) {
        if output != nil { return (outputVolume, outputMuted) }
        let device = HAL.defaultOutputDevice, scope = kAudioObjectPropertyScopeOutput
        return (HAL.value(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0), scope),
                HAL.value(device, kAudioDevicePropertyMute, UInt32(0), scope) != 0)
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

    /// Called when the menu closes: drop taps for apps back at 100% and persist.
    func settle() {
        for key in taps.keys where gains[key] == nil { taps[key] = nil }
        updateExclusions()
        save()
    }

    /// Refreshes playing state; cheap enough to call every time the menu opens.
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

    /// The gain the output volume applies.
    private var outputGain: Float {
        output == nil ? 1 : outputMuted ? 0 : Self.taper(outputVolume)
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
            // Back at 100%: drop the tap once the volume keys have settled.
            let work = DispatchWorkItem { [weak self] in self?.outputTap = nil }
            outputSettle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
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

    /// Mixer's own playback, apps with their own tap (already scaled by the
    /// output gain) and apps playing to another device stay out of the
    /// system-wide tap.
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
        // Re-check whenever an app moves between devices.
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

    /// Process lists change in bursts (a browser tab spawns several helpers).
    private func queueRescan() {
        guard !rescanQueued else { return }
        rescanQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.rescanQueued = false
            self?.rescan()
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(gains.mapValues { Double($0) }, forKey: defaultsKey)
        defaults.set(volumes.mapValues { Double($0) }, forKey: volumesKey)
        defaults.set(muted.sorted(), forKey: mutedKey)
    }
}
