import AppKit

// The tap sits at the HID level, ahead of every session tap, so BetterDisplay's media-key tap
// can't swallow the keys first.
final class VolumeKeys {
    enum Key { case up, down, mute, brightnessUp, brightnessDown, keyboardUp, keyboardDown }

    private static let systemDefinedEventType: CGEventMask = 14
    private static let auxControlButtonsSubtype = 8
    private static let soundUp = 0
    private static let soundDown = 1
    private static let mute = 7
    private static let brightnessUp = 2
    private static let brightnessDown = 3
    private static let illuminationUp = 21
    private static let illuminationDown = 22
    private static let keyCodeMask = 0xFFFF_0000
    private static let keyCodeShift = 16
    private static let keyStateMask = 0xFF00
    private static let keyStateShift = 8
    private static let keyDownState = 0xA
    private static let accessibilityGrantDelay = 0.5

    private let handler: (Key, _ down: Bool, _ fine: Bool) -> Bool
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var trustObserver: NSObjectProtocol?

    var isEnabled = false {
        didSet {
            if isEnabled { install() } else { remove() }
        }
    }

    init(handler: @escaping (Key, _ down: Bool, _ fine: Bool) -> Bool) { self.handler = handler }

    private func install() {
        guard tap == nil else { return }
        let systemDefined = CGEventMask(1) << Self.systemDefinedEventType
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

    private func requestAccess() {
        guard trustObserver == nil else { return }
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        trustObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // Posted slightly before the new permission takes effect, and a tap made before
            // the grant may never get events.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.accessibilityGrantDelay) {
                guard let self, self.isEnabled else { return }
                self.remove()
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
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype,
              let key = Self.key(forCode: (nsEvent.data1 & Self.keyCodeMask) >> Self.keyCodeShift) else { return pass }
        let modifiers = nsEvent.modifierFlags.intersection([.option, .shift])
        // Option plus the key opens its System Settings pane.
        if modifiers == .option { return pass }
        let down = (nsEvent.data1 & Self.keyStateMask) >> Self.keyStateShift == Self.keyDownState
        return handler(key, down, modifiers == [.option, .shift]) ? nil : pass
    }

    private static func key(forCode code: Int) -> Key? {
        switch code {
        case soundUp: return .up
        case soundDown: return .down
        case mute: return .mute
        case brightnessUp: return .brightnessUp
        case brightnessDown: return .brightnessDown
        case illuminationUp: return .keyboardUp
        case illuminationDown: return .keyboardDown
        default: return nil
        }
    }
}
