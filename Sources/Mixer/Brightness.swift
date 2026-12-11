import AppKit

/// Brightness of displays macOS dims itself (the built-in one, Apple displays),
/// through the private DisplayServices calls the system uses.
enum Brightness {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static func fn<T>(_ name: String, _: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: T.self) } }
    private static let canChange = fn("DisplayServicesCanChangeBrightness", (@convention(c) (CGDirectDisplayID) -> Bool).self)
    private static let get = fn("DisplayServicesGetBrightness",
                                (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let set = fn("DisplayServicesSetBrightness", (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)

    /// The display under the pointer, if macOS can set its brightness.
    static var displayUnderPointer: CGDirectDisplayID? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              canChange?(id) == true else { return nil }
        return id
    }

    static func value(_ display: CGDirectDisplayID) -> Float {
        var value: Float = 0
        _ = get?(display, &value)
        return value
    }

    static func setValue(_ value: Float, _ display: CGDirectDisplayID) { _ = set?(display, value) }
}

/// The built-in keyboard's backlight, through CoreBrightness's private client.
enum KeyboardBrightness {
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
    }()
    private static let keyboard: UInt64? = (client?.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?
        .takeRetainedValue() as? [NSNumber])?.first?.uint64Value

    private static func call<T>(_ name: String, _: T.Type) -> (NSObject, Selector, T)? {
        let selector = NSSelectorFromString(name)
        guard let client, client.responds(to: selector), let imp = client.method(for: selector) else { return nil }
        return (client, selector, unsafeBitCast(imp, to: T.self))
    }

    static var isAvailable: Bool { keyboard != nil }

    static var value: Float {
        guard let keyboard, let (c, s, f) = call("brightnessForKeyboard:",
            (@convention(c) (NSObject, Selector, UInt64) -> Float).self) else { return 0 }
        return f(c, s, keyboard)
    }

    static func setValue(_ value: Float) {
        guard let keyboard, let (c, s, f) = call("setBrightness:forKeyboard:",
            (@convention(c) (NSObject, Selector, Float, UInt64) -> Bool).self) else { return }
        _ = f(c, s, value, keyboard)
    }
}
