import AppKit

final class MenuController: NSObject, NSMenuDelegate {
    private let mixer: Mixer
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var icons: [String: NSImage] = [:]
    // Tighter than squareLength's padding.
    private static let glyphPadding: CGFloat = 6
    private static let appIconSize: CGFloat = 20
    var onClassicHUDChange: (() -> Void)?

    static var classicHUD: Bool { UserDefaults.standard.bool(forKey: "classicHUD") }

    init(mixer: Mixer) {
        self.mixer = mixer
        super.init()
        let glyph = Self.glyph()
        item.button?.image = glyph
        item.length = glyph.size.width + Self.glyphPadding
        menu.delegate = self
        item.menu = menu
    }

    private static let glyphSize = NSSize(width: 14, height: 16)
    private static let faderLevels: [CGFloat] = [0.38, 0.85, 0.6]
    private static let faderSpacing: CGFloat = 5
    private static let faderTravel: CGFloat = 12
    private static let emptyTrackAlpha: CGFloat = 0.35

    private static func glyph() -> NSImage {
        let image = NSImage(size: glyphSize, flipped: false) { _ in
            for (index, level) in faderLevels.enumerated() {
                let x = 2 + CGFloat(index) * faderSpacing, knobY = 2 + faderTravel * level
                NSColor.black.withAlphaComponent(emptyTrackAlpha).setFill()
                NSBezierPath(roundedRect: NSRect(x: x - 0.75, y: knobY, width: 1.5, height: 14 - knobY),
                             xRadius: 0.75, yRadius: 0.75).fill()
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: x - 0.75, y: 1, width: 1.5, height: knobY - 1),
                             xRadius: 0.75, yRadius: 0.75).fill()
                NSBezierPath(roundedRect: NSRect(x: x - 2.25, y: knobY - 1.1, width: 4.5, height: 2.2),
                             xRadius: 1.1, yRadius: 1.1).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Mixer"
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        mixer.rescan()
        menu.removeAllItems()
        if let output = mixer.output {
            let row = NSMenuItem()
            row.view = VolumeRow(
                name: output.name, icon: NSImage(systemSymbolName: "hifispeaker.fill", accessibilityDescription: nil)!,
                max: 1, detent: false,
                get: { [mixer] in mixer.outputMuted ? 0 : mixer.outputVolume },
                set: { [mixer] in mixer.setOutputVolume($0) },
                onMute: { [mixer] in mixer.toggleOutputMute() })
            menu.addItem(row)
            menu.addItem(.separator())
        }
        let visible = mixer.apps.filter { $0.isPlaying || mixer.gain(for: $0.key) != 1 }
        if visible.isEmpty {
            let empty = NSMenuItem(title: "No apps playing audio", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for app in visible {
            let row = NSMenuItem()
            row.view = VolumeRow(
                name: app.name, icon: icon(for: app), max: Mixer.maxGain, detent: true,
                get: { [mixer] in mixer.gain(for: app.key) },
                set: { [mixer] in mixer.setGain($0, for: app.key) },
                onMute: { [mixer] in mixer.toggleMute(app.key) })
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let classic = NSMenuItem(title: "Classic Volume & Brightness HUD", action: #selector(toggleClassicHUD), keyEquivalent: "")
        classic.target = self
        classic.state = Self.classicHUD ? .on : .off
        menu.addItem(classic)
        let reset = NSMenuItem(title: "Reset All to 100%", action: #selector(resetAll), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)
        menu.addItem(NSMenuItem(title: "Quit Mixer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func menuDidClose(_ menu: NSMenu) { mixer.settle() }

    @objc private func resetAll() { mixer.resetAll() }

    @objc private func toggleClassicHUD() {
        UserDefaults.standard.set(!Self.classicHUD, forKey: "classicHUD")
        onClassicHUDChange?()
    }

    private func icon(for app: AudioApp) -> NSImage {
        if let cached = icons[app.key] { return cached }
        let image = app.iconPath.map { NSWorkspace.shared.icon(forFile: $0) }
            ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
        image.size = NSSize(width: Self.appIconSize, height: Self.appIconSize)
        icons[app.key] = image
        return image
    }
}

private final class VolumeRow: NSView {
    private let get: () -> Float
    private let set: (Float) -> Void
    private let toggle: () -> Void
    private let detent: Bool
    private let slider: NSSlider
    private let percent = NSTextField(labelWithString: "")
    private let mute: NSButton
    private static let rowSize = NSSize(width: 280, height: 46)
    private static let detentTolerance: Float = 0.03
    private static let mutedIconAlpha: CGFloat = 0.35

    init(name: String, icon: NSImage, max: Float, detent: Bool, get: @escaping () -> Float,
         set: @escaping (Float) -> Void, onMute: @escaping () -> Void) {
        self.get = get
        self.set = set
        toggle = onMute
        self.detent = detent
        slider = NSSlider(value: Double(get()), minValue: 0, maxValue: Double(max), target: nil, action: nil)
        mute = NSButton(image: icon, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.rowSize.width, height: Self.rowSize.height))

        mute.isBordered = false
        mute.imagePosition = .imageOnly
        mute.toolTip = "Mute / unmute"
        mute.target = self
        mute.action = #selector(toggleMute)
        mute.frame = NSRect(x: 14, y: 12, width: 22, height: 22)

        let name = NSTextField(labelWithString: name)
        name.font = .menuFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.frame = NSRect(x: 44, y: 25, width: 168, height: 17)

        percent.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right
        percent.frame = NSRect(x: 216, y: 26, width: 50, height: 15)

        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slide)
        slider.frame = NSRect(x: 42, y: 4, width: 226, height: 20)

        [mute, name, percent, slider].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func slide() {
        var value = Float(slider.doubleValue)
        if detent, abs(value - 1) < Self.detentTolerance { value = 1 }
        set(value)
        refresh()
    }

    @objc private func toggleMute() {
        toggle()
        slider.doubleValue = Double(get())
        refresh()
    }

    private func refresh() {
        let gain = get()
        percent.stringValue = gain == 0 ? "Muted" : "\(Int((gain * 100).rounded()))%"
        mute.alphaValue = gain == 0 ? Self.mutedIconAlpha : 1
    }
}
