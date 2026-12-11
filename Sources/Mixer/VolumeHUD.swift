import AppKit
import SwiftUI

/// The macOS 27.2 volume banner, redrawn because ControlCenter only shows its
/// own for entitled Apple clients: a 307×66 pt glass capsule 10 pt under the
/// right end of the menu bar, with a speaker glyph and a 16-segment level.
/// The classic style lays the same glass and motion out as the pre-Tahoe HUD.
final class VolumeHUD: NSObject {
    enum Style { case banner, classic }
    enum Kind { case volume, brightness, keyboard }
    /// Takes effect the next time the HUD appears.
    var style = Style.banner

    private let panel: NSPanel
    private let level = HUDLevel()
    private var hideWork: DispatchWorkItem?
    private var link: CADisplayLink?
    private var spring = Spring()

    /// Room around the glass, as in the banner's own window: its edges refract
    /// what lies just outside them, which a window cut at the glass can't see.
    private static let margin = NSEdgeInsets(top: 10, left: 30, bottom: 75, right: 30)
    private static let size = NSSize(width: 307, height: 66)
    static let classicMargin: CGFloat = 20
    static let classicSize: CGFloat = 200

    override init() {
        let frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let margin = Self.margin
        let host = NSHostingView(rootView: HUDView(level: level, margin: EdgeInsets(
            top: margin.top, leading: margin.left, bottom: margin.bottom, trailing: margin.right)))
        host.frame = frame
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        super.init()
    }

    func show(_ value: Float, muted: Bool = false, kind: Kind = .volume) {
        let value = muted ? 0 : CGFloat(value)
        let shown = spring.target == 1
        // Hitting either end bounces the glyph, but only while it's up.
        if shown && kind == level.kind && (value <= 0 || value >= 1) && Self.end(value) != Self.end(level.value) {
            level.bounces += 1
        }
        level.kind = kind
        level.value = value
        if shown {
            withAnimation(.spring(duration: 0.15, bounce: 0)) { level.fill = value }  // fitted from ControlCenter
        } else {
            level.fill = value
        }
        if !shown {
            if !panel.isVisible {
                place()
                panel.displayIfNeeded()
                apply(0)
                panel.orderFrontRegardless()
            }
            animate(to: 1)
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.animate(to: 0) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// The banner hangs under the right end of the menu bar of the main screen;
    /// the classic HUD sits centred 140 pt above the bottom of the screen under the pointer.
    private func place() {
        level.classic = style == .classic
        if level.classic {
            let mouse = NSEvent.mouseLocation, side = Self.classicSize + 2 * Self.classicMargin
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
            else { return }
            panel.setFrame(NSRect(x: (screen.frame.midX - side / 2).rounded(), y: screen.frame.minY + 140 - Self.classicMargin,
                                  width: side, height: side), display: false)
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
            let margin = Self.margin, area = screen.visibleFrame  // its top is the bottom of the menu bar
            let height = margin.bottom + Self.size.height + margin.top
            panel.setFrame(NSRect(x: screen.frame.maxX - 10 - Self.size.width - margin.left, y: area.maxY - height,
                                  width: margin.left + Self.size.width + margin.right, height: height), display: false)
        }
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private static func end(_ value: CGFloat) -> Int { value <= 0 ? -1 : value >= 1 ? 1 : 0 }

    /// The banner comes and goes as one progress value on SwiftUI's default
    /// spring (critically damped, 0.5 s response): its glass materializes
    /// (every setting from neutral to its own), the highlight and content fade
    /// in, and it grows from 90% around the window's top centre. All sampled
    /// from ControlCenter while it animated.
    private struct Spring {
        static let omega = 2 * Double.pi / 0.5
        var from = 0.0, velocity = 0.0, target = 0.0, start = CACurrentMediaTime()

        func state(at time: CFTimeInterval) -> (value: Double, velocity: Double) {
            let t = time - start, x = from - target, decay = exp(-Self.omega * t)
            let k = velocity + Self.omega * x
            return (target + (x + k * t) * decay, (velocity - Self.omega * k * t) * decay)
        }
    }

    private func animate(to target: Double) {
        let now = CACurrentMediaTime()
        let current = spring.state(at: now)
        spring = Spring(from: current.value, velocity: current.velocity, target: target, start: now)
        if link == nil, let view = panel.contentView {
            link = view.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let (value, velocity) = spring.state(at: link.targetTimestamp)
        guard abs(value - spring.target) < 0.0005 && abs(velocity) < 0.01 else { return apply(value) }
        apply(spring.target)
        link.invalidate()
        self.link = nil
        if spring.target == 0 { panel.orderOut(nil) }
    }

    /// The banner's glass settings, read from ControlCenter on macOS 27.2: no
    /// blur, stronger refraction reaching 4.7 pt past the edge, and a key/fill
    /// highlight that SwiftUI's `.clear` glass leaves off in a non-key window.
    /// The `materializing` ones run from the neutral value to this one as it appears.
    /// The layers and filters are private; anything not found keeps its stock look.
    private static let glassSettings: [String: Double] = [
        "inputBlurRadius": 0, "inputBlurOpacity0": 0, "inputBlurOpacity1": 0, "inputBlurOpacity2": 0, "inputBlurOpacity3": 0,
        "inputBlurDistance0": -100, "inputBlurDistance1": -1, "inputBlurDistance2": 0, "inputBlurDistance3": 0,
        "inputRefractionDistance0": -1, "inputRefractionDistance1": 0,
        "inputFaceColorMatrixMaxLuma": 1, "inputFaceColorMatrixMaxLumaSDR": 1,
        "inputBleedAmount": 0, "inputBleedHeight": 0, "inputBleedBlurRadius": 0, "inputBleedOpacity": 0,
        "inputBleedDarkenBlend": 1, "inputBleedColorMatrixWhite": 1, "inputBleedColorMatrixBlack": 0.75,
        "inputBleedColorMatrixSaturation": 1.2,
        "inputKeyFillHighlightAmount": 0.4, "inputKeyFillHighlightColorBias": -0.3, "inputKeyFillHighlightEffectOffset": -0.5,
        "inputKeyFillHighlightHeight": 0.5, "inputKeyFillHighlightAngle": .pi / 2,
        "inputKeyFillHighlightSpread": 1.308996938995747, "inputKeyFillHighlightSpreadSDR": 1.308996938995747,
        "inputSDRGradientDistance0": 0, "inputSDRGradientDistance1": 0, "inputShadowOpacity": 0,
    ]
    private static let materializing: [String: (neutral: Double, value: Double)] = [
        "inputInnerRefractionAmount": (0, -80), "inputInnerRefractionHeight": (0, 14.85),
        "inputOuterRefractionAmount": (0, 4.7124), "inputOuterRefractionHeight": (0, 2.3562),
        "inputRefractionOpacity": (0, 0.1525), "inputFaceOpacity": (0, 1),
        "inputFaceColorMatrixBlack": (0, 0.125), "inputFaceColorMatrixWhite": (1, 0.8),
        "inputFaceColorMatrixSaturation": (1, 1.2),
    ]
    private static var highlightMatrix: [Float] = [1.3192, -0.0478, -0.0047, 0, 0.2, -0.0142, 1.2856, -0.0048, 0, 0.2,
                                                   -0.0142, -0.0476, 1.3285, 0, 0.2, 0, 0, 0, 1, 0]

    private weak var backdrop: CALayer?
    private weak var highlight: CALayer?

    /// Finds SwiftUI's glass layers: the backdrop with the glass filter and
    /// the shape layer that draws the key/fill highlight.
    private func findGlass() {
        func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
        guard let root = panel.contentView?.layer else { return }
        for layer in layers(root) {
            switch String(describing: type(of: layer)) {
            case "CABackdropLayer" where layer.filters?.contains(where: { "\($0)" == "glassBackground" }) == true:
                backdrop = layer
                layer.setValue(4.7124, forKey: "marginWidth")
            case "CASDFLayer" where (layer.value(forKey: "effect") as? NSObject).map({ "\(type(of: $0))" }) == "CASDFKeyFillHighlightEffect":
                highlight = layer
                layer.opacity = 1
                layer.filters = Self.copies(layer.filters, "vibrantColorMatrix") { copy in
                    copy.setValue(NSValue(bytes: &Self.highlightMatrix, objCType: "{CAColorMatrix=ffffffffffffffffffff}"),
                                  forKey: "inputColorMatrix")
                }
            default: continue
            }
        }
    }

    /// Core Animation ignores edits to filters and effects it has committed, so swap in copies.
    private static func copies(_ filters: [Any]?, _ name: String, _ edit: (NSObject) -> Void) -> [Any]? {
        filters?.map { filter in
            guard "\(filter)" == name, let copy = (filter as? NSObject)?.copy() as? NSObject else { return filter }
            edit(copy)
            return copy
        }
    }

    private func apply(_ progress: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // SwiftUI rewrites its glass filter when it updates, so let it go first.
        level.progress = progress
        panel.alphaValue = min(1, 4 * progress)  // the glass rim outlasts the neutral settings
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        if backdrop?.superlayer == nil || highlight?.superlayer == nil { findGlass() }
        backdrop?.filters = Self.copies(backdrop?.filters, "glassBackground") { copy in
            for (key, value) in Self.glassSettings { copy.setValue(value, forKey: key) }
            for (key, (neutral, value)) in Self.materializing { copy.setValue(neutral + (value - neutral) * progress, forKey: key) }
            copy.setValue(CGColor(gray: 0, alpha: 0), forKey: "inputFaceColorMatrixFillColor")
        }
        if let highlight, let effect = (highlight.value(forKey: "effect") as? NSObject)?.copy() as? NSObject {
            effect.setValue(CGColor(gray: 1, alpha: progress), forKey: "keyColor")
            effect.setValue(CGColor(gray: 1, alpha: progress), forKey: "fillColor")
            highlight.setValue(effect, forKey: "effect")
            highlight.opacity = 1  // SwiftUI keeps it at 0 outside the key window
        }
        CATransaction.commit()
    }
}

@Observable private final class HUDLevel {
    var classic = false
    var kind = VolumeHUD.Kind.volume
    var value: CGFloat = 0  // 0 when muted; picks the glyph at once
    var fill: CGFloat = 0  // springs to `value` while the banner is up
    var bounces = 0
    var progress = 0.0  // of the banner coming in, for the content's fade
}

/// Speaker glyph and the 16-segment level inside the glass, laid out like the
/// banner's own SwiftUI view (frames read from ControlCenter). Inside the
/// glass, `.tertiary` gets the banner's vibrancy: the backdrop plus 0.11.
private struct BannerView: View {
    let level: HUDLevel
    let margin: EdgeInsets

    var body: some View {
        let value = level.value
        let content = ZStack(alignment: .topLeading) {
            Color.clear
            Image(systemName: Self.symbol(value))
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.white)
                .contentTransition(.identity)  // waves swap at once
                .symbolEffect(.bounce.up.byLayer, value: level.bounces)
                .frame(width: 100, height: 66, alignment: .leading)  // left edge pinned, as the waves come and go
                .offset(x: 16, y: value <= 0 ? 1 : 0)  // the slashed speaker sits a point lower
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(.tertiary)
                Rectangle().fill(.white).frame(width: (214 * level.fill * 2).rounded() / 2)  // to the pixel at rest
            }
            .frame(width: 214, height: 4)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .mask(Segments())
            .offset(x: 62, y: 31)
        }
        .opacity(level.progress)
        .frame(width: 307, height: 66)
        .environment(\.colorScheme, .dark)
        // Grows from 90% around the window's top centre, as the banner does;
        // a layer transform above SwiftUI would scale the glass shape less than its content.
        let scale = 0.9 + 0.1 * level.progress
        if #available(macOS 26, *) {
            content.glassEffect(.clear, in: Capsule()).padding(margin).scaleEffect(scale, anchor: .top)
        } else {
            content.background(.ultraThinMaterial, in: Capsule()).padding(margin).scaleEffect(scale, anchor: .top)
        }
    }

    /// The waves follow the level in thirds.
    static func symbol(_ value: CGFloat) -> String {
        value <= 0 ? "speaker.slash.fill"
            : value <= 1.0 / 3 ? "speaker.wave.1.fill" : value <= 2.0 / 3 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// 16 cells of 214/16 pt; each after the first gives up its leading point to the gap.
private struct Segments: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cell = rect.width / 16
        for i in 0..<16 {
            let lead: CGFloat = i == 0 ? 0 : 1
            path.addRect(CGRect(x: rect.minX + cell * CGFloat(i) + lead, y: rect.minY, width: cell - lead, height: rect.height))
        }
        return path
    }
}

private struct HUDView: View {
    let level: HUDLevel
    let margin: EdgeInsets

    var body: some View {
        if level.classic { ClassicView(level: level) } else { BannerView(level: level, margin: margin) }
    }
}

/// The pre-Tahoe HUD's layout, measured from OSDUIHelper (still shipped, no
/// longer used): a 200 pt square with 18 pt continuous corners, the glyph in
/// the upper part and a 161×8 pt track at (20, 172) holding 16 cells of 9×6 pt
/// on a 10 pt pitch. Glass, glyphs and motion are the banner's.
private struct ClassicView: View {
    let level: HUDLevel

    var body: some View {
        let value = level.value, side = VolumeHUD.classicSize
        let content = ZStack(alignment: .topLeading) {
            Color.clear
            Group {
                switch level.kind {
                case .brightness:
                    Image(systemName: "sun.max")
                        .font(.system(size: 107, weight: .regular))
                        .frame(width: side, height: 174)  // centred on (100, 87)
                case .keyboard:
                    // The old HUD's kBright; at 0 its kBrightOff keeps only the middle bar.
                    Image(systemName: "light.max")
                        .font(.system(size: 92, weight: .regular))
                        .frame(width: side, height: 162)  // centred on (100, 81)
                        .mask(alignment: .top) {
                            let off = value <= 0
                            Rectangle().frame(width: off ? 56 : side, height: side).offset(y: off ? 92 : 0)
                        }
                case .volume:
                    // Speaker's left edge pinned as the waves come and go; the
                    // slashed one is centred like the old muted glyph. Centred at y 88.5.
                    Image(systemName: BannerView.symbol(value))
                        .font(.system(size: 77, weight: .regular))
                        .frame(width: side, height: 177, alignment: value <= 0 ? .center : .leading)
                        .offset(x: value <= 0 ? 0 : 38.5, y: value <= 0 ? 3 : 0)
                }
            }
            .foregroundStyle(.white)
            .contentTransition(.identity)
            .symbolEffect(.bounce.up.byLayer, value: level.bounces)
            Rectangle().fill(.black.opacity(0.3)).frame(width: 161, height: 8).offset(x: 20, y: 172)
            Cells(fill: level.fill).fill(.white).frame(width: 161, height: 8).offset(x: 20, y: 172)
        }
        .opacity(level.progress)
        .frame(width: side, height: side)
        .environment(\.colorScheme, .dark)
        let scale = 0.9 + 0.1 * level.progress
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.clear, in: shape).padding(VolumeHUD.classicMargin).scaleEffect(scale)
        } else {
            content.background(.ultraThinMaterial, in: shape).padding(VolumeHUD.classicMargin).scaleEffect(scale)
        }
    }
}

/// The classic track's 16 cells, filled from the left in quarter cells.
private struct Cells: Shape {
    var fill: CGFloat
    var animatableData: CGFloat {
        get { fill }
        set { fill = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let filled = (fill * 64).rounded() / 4
        for i in 0..<16 {
            let width = min(max(filled - CGFloat(i), 0), 1) * 9
            guard width > 0 else { break }
            path.addRect(CGRect(x: rect.minX + 1 + 10 * CGFloat(i), y: rect.minY + 1, width: (width * 2).rounded(.down) / 2, height: 6))
        }
        return path
    }
}
