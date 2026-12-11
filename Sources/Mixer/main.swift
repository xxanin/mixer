import AppKit

if CommandLine.arguments.contains("--selftest") {
    SelfTest.run()
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: "--hud") {
    NSApplication.shared.setActivationPolicy(.accessory)
    SelfTest.hud(Array(CommandLine.arguments[(index + 1)...]))
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mixer: Mixer!
    private var menu: MenuController!
    private var keys: VolumeKeys!
    private let hud = VolumeHUD()

    func applicationDidFinishLaunching(_ notification: Notification) {
        mixer = Mixer()
        menu = MenuController(mixer: mixer)
        keys = VolumeKeys { [unowned self] key, down, fine in handle(key, down: down, fine: fine) }
        mixer.onOutputChange = { [unowned self] in update() }
        menu.onClassicHUDChange = { [unowned self] in update() }
        update()
        // With BetterDisplay's "OSD integration notification" on, DDC brightness changes arrive here.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(betterDisplayOSD), name: .init("com.betterdisplay.BetterDisplay.osd"),
            object: nil, suspensionBehavior: .deliverImmediately)
    }

    @objc private func betterDisplayOSD(_ note: Notification) {
        guard MenuController.classicHUD, let data = (note.object as? String)?.data(using: .utf8),
              let osd = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (osd["controlTarget"] as? String)?.hasSuffix("Brightness") == true,
              let value = osd["value"] as? Double, let max = osd["maxValue"] as? Double, max > 0 else { return }
        hud.show(Float(value / max), kind: .brightness)
    }

    private func update() {
        hud.style = MenuController.classicHUD ? .classic : .banner
        keys.isEnabled = MenuController.classicHUD || mixer.output != nil
    }

    // Brightness keys for displays macOS can't dim (DDC monitors) are left to BetterDisplay.
    private func handle(_ key: VolumeKeys.Key, down: Bool, fine: Bool) -> Bool {
        switch key {
        case .brightnessUp, .brightnessDown:
            guard MenuController.classicHUD, let display = Brightness.displayUnderPointer else { return false }
            guard down else { return true }
            let value = Mixer.step(Brightness.value(display), up: key == .brightnessUp, fine: fine)
            Brightness.setValue(value, display)
            hud.show(value, kind: .brightness)
        case .keyboardUp, .keyboardDown:
            guard MenuController.classicHUD, KeyboardBrightness.isAvailable else { return false }
            guard down else { return true }
            let value = Mixer.step(KeyboardBrightness.value, up: key == .keyboardUp, fine: fine)
            KeyboardBrightness.setValue(value)
            hud.show(value, kind: .keyboard)
        case .up, .down, .mute:
            guard MenuController.classicHUD || mixer.output != nil else { return false }
            guard down else { return true }
            if key == .mute { mixer.toggleVolumeMute() } else { mixer.stepVolume(up: key == .up, fine: fine) }
            let volume = mixer.volume
            hud.show(volume.value, muted: volume.muted)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { mixer.shutdown() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
