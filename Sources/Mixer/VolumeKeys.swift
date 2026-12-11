import AppKit

/// Takes over the volume keys while the output device has no volume control,
/// where macOS would only show its greyed-out banner, and the volume and
/// display and keyboard brightness keys while the classic HUD is on. The
/// event tap exists only in those states, so otherwise the keys never pass
/// through Mixer. It sits at the HID level, ahead of every session tap:
/// BetterDisplay's media-key tap, re-created later, would otherwise swallow
/// the keys before Mixer sees them.
final class VolumeKeys {
    enum Key { case up, down, mute, brightnessUp, brightnessDown, keyboardUp, keyboardDown }

    /// Called for key down (and repeats) and key up; returns whether Mixer takes the key.
    private let handler: (Key, _ down: Bool, _ fine: Bool) -> Bool
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustObserver: NSObjectProtocol?

    var isEnabled = false {
        didSet { isEnabled ? install() : remove() }
    }

    init(handler: @escaping (Key, _ down: Bool, _ fine: Bool) -> Bool) { self.handler = handler }

    private func install() {
        guard tap == nil else { return }
        let systemDefined = CGEventMask(1) << 14  // NX_SYSDEFINED: media keys
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: systemDefined,
            callback: { _, type, event, info in
                Unmanaged<VolumeKeys>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return requestAccess() }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func remove() {
        guard let tap else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    /// Event taps need Accessibility access: ask once, then retry when it changes.
    private func requestAccess() {
        guard trustObserver == nil else { return }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        trustObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // Posted slightly before the new permission takes effect.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let self, self.isEnabled else { return }
                self.remove()  // a tap made before the grant may never get events
                self.install()
            }
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }  // aux control buttons
        let key: Key
        switch (ns.data1 & 0xFFFF_0000) >> 16 {
        case 0: key = .up       // NX_KEYTYPE_SOUND_UP
        case 1: key = .down     // NX_KEYTYPE_SOUND_DOWN
        case 7: key = .mute     // NX_KEYTYPE_MUTE
        case 2: key = .brightnessUp    // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: key = .brightnessDown  // NX_KEYTYPE_BRIGHTNESS_DOWN
        case 21: key = .keyboardUp     // NX_KEYTYPE_ILLUMINATION_UP
        case 22: key = .keyboardDown   // NX_KEYTYPE_ILLUMINATION_DOWN
        default: return pass
        }
        let modifiers = ns.modifierFlags.intersection([.option, .shift])
        if modifiers == .option { return pass }  // ⌥ + the key opens its settings pane
        let down = (ns.data1 & 0xFF00) >> 8 == 0xA  // key down (and repeats)
        return handler(key, down, modifiers == [.option, .shift]) ? nil : pass
    }
}
