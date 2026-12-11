import AppKit

// Displays macOS dims itself (built-in, Apple displays), through the private DisplayServices calls.
enum Brightness {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static func function<T>(_ name: String, _: T.Type) -> T? {
        dlsym(lib, name).map { unsafeBitCast($0, to: T.self) }
    }
    private static let canChange = function("DisplayServicesCanChangeBrightness", (@convention(c) (CGDirectDisplayID) -> Bool).self)
    private static let get = function("DisplayServicesGetBrightness",
                                (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let set = function("DisplayServicesSetBrightness", (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)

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

// The built-in keyboard backlight, through CoreBrightness's private client.
enum KeyboardBrightness {
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
    }()
    private static let keyboard: UInt64? = (client?.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?
        .takeRetainedValue() as? [NSNumber])?.first?.uint64Value

    private struct Method<T> {
        let target: NSObject
        let selector: Selector
        let function: T
    }

    private static func method<T>(_ name: String, _: T.Type) -> Method<T>? {
        let selector = NSSelectorFromString(name)
        guard let client, client.responds(to: selector), let imp = client.method(for: selector) else { return nil }
        return Method(target: client, selector: selector, function: unsafeBitCast(imp, to: T.self))
    }

    static var isAvailable: Bool { keyboard != nil }

    static var value: Float {
        guard let keyboard, let get = method("brightnessForKeyboard:",
            (@convention(c) (NSObject, Selector, UInt64) -> Float).self) else { return 0 }
        return get.function(get.target, get.selector, keyboard)
    }

    static func setValue(_ value: Float) {
        guard let keyboard, let set = method("setBrightness:forKeyboard:",
            (@convention(c) (NSObject, Selector, Float, UInt64) -> Bool).self) else { return }
        _ = set.function(set.target, set.selector, value, keyboard)
    }
}
