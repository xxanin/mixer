import AppKit
import SwiftUI

// The macOS 27.2 volume banner, redrawn because ControlCenter only shows its own for entitled Apple
// clients. Banner values were read from ControlCenter, classic HUD values from OSDUIHelper.
final class VolumeHUD: NSObject {
    enum Style { case banner, classic }
    enum Kind { case volume, brightness, keyboard }
    var style = Style.banner

    private let panel: NSPanel
    private let level = HUDLevel()
    private var hideWork: DispatchWorkItem?
    private var link: CADisplayLink?
    private var spring = Spring()

    // Room around the glass, as in the banner's own window: its edges refract what lies just outside.
    private static let margin = NSEdgeInsets(top: 10, left: 30, bottom: 75, right: 30)
    private static let size = NSSize(width: 307, height: 66)
    private static let bannerRightInset: CGFloat = 10
    static let classicMargin: CGFloat = 20
    static let classicSize: CGFloat = 200
    private static let classicBottomOffset: CGFloat = 140
    private static let initialPanelSide: CGFloat = 100
    private static let fillSpringDuration = 0.15
    private static let hideDelay: Double = 1
    private static let settleDistance = 0.0005
    private static let settleVelocity = 0.01
    private static let refractionMargin = 4.7124
    // The glass rim outlasts the neutral settings, so the window fades in faster than they change.
    private static let windowFadeInRate: Double = 4

    override init() {
        let frame = NSRect(x: 0, y: 0, width: Self.initialPanelSide, height: Self.initialPanelSide)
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
            withAnimation(.spring(duration: Self.fillSpringDuration, bounce: 0)) { level.fill = value }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
    }

    private func place() {
        level.classic = style == .classic
        if level.classic {
            let mouse = NSEvent.mouseLocation, side = Self.classicSize + 2 * Self.classicMargin
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
            else { return }
            panel.setFrame(NSRect(x: (screen.frame.midX - side / 2).rounded(),
                                  y: screen.frame.minY + Self.classicBottomOffset - Self.classicMargin,
                                  width: side, height: side), display: false)
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
            // visibleFrame's top is the bottom of the menu bar.
            let margin = Self.margin, area = screen.visibleFrame
            let height = margin.bottom + Self.size.height + margin.top
            panel.setFrame(NSRect(x: screen.frame.maxX - Self.bannerRightInset - Self.size.width - margin.left,
                                  y: area.maxY - height,
                                  width: margin.left + Self.size.width + margin.right, height: height), display: false)
        }
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private static func end(_ value: CGFloat) -> Int {
        if value <= 0 { return -1 }
        if value >= 1 { return 1 }
        return 0
    }

    // One progress value on SwiftUI's default spring (critically damped, 0.5 s response) drives the
    // banner's glass, highlight, fade and growth, as sampled from ControlCenter while it animated.
    private struct Spring {
        static let omega = 2 * Double.pi / 0.5
        var from = 0.0, velocity = 0.0, target = 0.0, start = CACurrentMediaTime()

        struct State {
            let value: Double
            let velocity: Double
        }

        func state(at time: CFTimeInterval) -> State {
            let elapsed = time - start, displacement = from - target, decay = exp(-Self.omega * elapsed)
            let coefficient = velocity + Self.omega * displacement
            return State(value: target + (displacement + coefficient * elapsed) * decay,
                         velocity: (velocity - Self.omega * coefficient * elapsed) * decay)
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
        let state = spring.state(at: link.targetTimestamp)
        guard abs(state.value - spring.target) < Self.settleDistance && abs(state.velocity) < Self.settleVelocity
        else { return apply(state.value) }
        apply(spring.target)
        link.invalidate()
        self.link = nil
        if spring.target == 0 { panel.orderOut(nil) }
    }

    // Read from ControlCenter on macOS 27.2: no blur, stronger refraction reaching 4.7 pt past the edge,
    // and the key/fill highlight `.clear` glass leaves off in a non-key window. The layers and filters
    // are private; anything not found keeps its stock look.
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

    private struct Materializing {
        let neutral: Double
        let value: Double
    }

    // These run from the neutral value to the banner's own as it appears.
    private static let materializing: [String: Materializing] = [
        "inputInnerRefractionAmount": Materializing(neutral: 0, value: -80),
        "inputInnerRefractionHeight": Materializing(neutral: 0, value: 14.85),
        "inputOuterRefractionAmount": Materializing(neutral: 0, value: 4.7124),
        "inputOuterRefractionHeight": Materializing(neutral: 0, value: 2.3562),
        "inputRefractionOpacity": Materializing(neutral: 0, value: 0.1525),
        "inputFaceOpacity": Materializing(neutral: 0, value: 1),
        "inputFaceColorMatrixBlack": Materializing(neutral: 0, value: 0.125),
        "inputFaceColorMatrixWhite": Materializing(neutral: 1, value: 0.8),
        "inputFaceColorMatrixSaturation": Materializing(neutral: 1, value: 1.2),
    ]
    private static var highlightMatrix: [Float] = [1.3192, -0.0478, -0.0047, 0, 0.2, -0.0142, 1.2856, -0.0048, 0, 0.2,
                                                   -0.0142, -0.0476, 1.3285, 0, 0.2, 0, 0, 0, 1, 0]

    private weak var backdrop: CALayer?
    private weak var highlight: CALayer?

    private func findGlass() {
        func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
        guard let root = panel.contentView?.layer else { return }
        for layer in layers(root) {
            switch String(describing: type(of: layer)) {
            case "CABackdropLayer" where layer.filters?.contains(where: { "\($0)" == "glassBackground" }) == true:
                backdrop = layer
                layer.setValue(Self.refractionMargin, forKey: "marginWidth")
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

    // Core Animation ignores edits to filters and effects it has committed, so swap in copies.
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
        panel.alphaValue = min(1, Self.windowFadeInRate * progress)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        if backdrop?.superlayer == nil || highlight?.superlayer == nil { findGlass() }
        backdrop?.filters = Self.copies(backdrop?.filters, "glassBackground") { copy in
            for (key, value) in Self.glassSettings { copy.setValue(value, forKey: key) }
            for (key, setting) in Self.materializing {
                copy.setValue(setting.neutral + (setting.value - setting.neutral) * progress, forKey: key)
            }
            copy.setValue(CGColor(gray: 0, alpha: 0), forKey: "inputFaceColorMatrixFillColor")
        }
        if let highlight, let effect = (highlight.value(forKey: "effect") as? NSObject)?.copy() as? NSObject {
            effect.setValue(CGColor(gray: 1, alpha: progress), forKey: "keyColor")
            effect.setValue(CGColor(gray: 1, alpha: progress), forKey: "fillColor")
            highlight.setValue(effect, forKey: "effect")
            // SwiftUI keeps it at 0 outside the key window.
            highlight.opacity = 1
        }
        CATransaction.commit()
    }
}

@Observable private final class HUDLevel {
    var classic = false
    var kind = VolumeHUD.Kind.volume
    var value: CGFloat = 0
    var fill: CGFloat = 0
    var bounces = 0
    var progress = 0.0
}

// Laid out like the banner's own SwiftUI view. Inside the glass, `.tertiary` gets the banner's
// vibrancy: the backdrop plus 0.11.
private struct BannerView: View {
    let level: HUDLevel
    let margin: EdgeInsets

    private static let glyphPointSize: CGFloat = 26
    private static let glyphFrame = CGSize(width: 100, height: 66)
    private static let glyphLeading: CGFloat = 16
    private static let mutedGlyphDrop: CGFloat = 1
    private static let trackCornerRadius: CGFloat = 2
    private static let trackWidth: CGFloat = 214
    private static let trackHeight: CGFloat = 4
    private static let trackOrigin = CGPoint(x: 62, y: 31)
    private static let bannerSize = CGSize(width: 307, height: 66)
    private static let appearScale = 0.9
    private static let appearScaleGrowth = 0.1

    var body: some View {
        let value = level.value
        let content = ZStack(alignment: .topLeading) {
            Color.clear
            Image(systemName: Self.symbol(value))
                .font(.system(size: Self.glyphPointSize, weight: .regular))
                .foregroundStyle(.white)
                .contentTransition(.identity)
                .symbolEffect(.bounce.up.byLayer, value: level.bounces)
                // Left edge pinned as the waves come and go.
                .frame(width: Self.glyphFrame.width, height: Self.glyphFrame.height, alignment: .leading)
                .offset(x: Self.glyphLeading, y: value <= 0 ? Self.mutedGlyphDrop : 0)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Self.trackCornerRadius, style: .continuous).fill(.tertiary)
                // Pixel-rounded so the fill ends on a pixel at rest.
                Rectangle().fill(.white).frame(width: (Self.trackWidth * level.fill * 2).rounded() / 2)
            }
            .frame(width: Self.trackWidth, height: Self.trackHeight)
            .clipShape(RoundedRectangle(cornerRadius: Self.trackCornerRadius, style: .continuous))
            .mask(Segments())
            .offset(x: Self.trackOrigin.x, y: Self.trackOrigin.y)
        }
        .opacity(level.progress)
        .frame(width: Self.bannerSize.width, height: Self.bannerSize.height)
        .environment(\.colorScheme, .dark)
        // A layer transform above SwiftUI would scale the glass shape less than its content.
        let scale = Self.appearScale + Self.appearScaleGrowth * level.progress
        if #available(macOS 26, *) {
            content.glassEffect(.clear, in: Capsule()).padding(margin).scaleEffect(scale, anchor: .top)
        } else {
            content.background(.ultraThinMaterial, in: Capsule()).padding(margin).scaleEffect(scale, anchor: .top)
        }
    }

    static func symbol(_ value: CGFloat) -> String {
        if value <= 0 { return "speaker.slash.fill" }
        if value <= 1.0 / 3 { return "speaker.wave.1.fill" }
        if value <= 2.0 / 3 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

// Each cell after the first gives up its leading point to the gap.
private struct Segments: Shape {
    private static let segmentCount = 16

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cell = rect.width / CGFloat(Self.segmentCount)
        for index in 0..<Self.segmentCount {
            let lead: CGFloat = index == 0 ? 0 : 1
            path.addRect(CGRect(x: rect.minX + cell * CGFloat(index) + lead, y: rect.minY,
                                width: cell - lead, height: rect.height))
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

// The pre-Tahoe HUD as measured from OSDUIHelper (still shipped, no longer used). Glass, glyphs and
// motion are the banner's.
private struct ClassicView: View {
    let level: HUDLevel

    private static let brightnessPointSize: CGFloat = 107
    private static let brightnessFrameHeight: CGFloat = 174
    private static let keyboardPointSize: CGFloat = 92
    private static let keyboardFrameHeight: CGFloat = 162
    private static let keyboardOffMaskWidth: CGFloat = 56
    private static let keyboardOffMaskOffset: CGFloat = 92
    private static let volumePointSize: CGFloat = 77
    private static let volumeFrameHeight: CGFloat = 177
    private static let volumeGlyphLeading: CGFloat = 38.5
    private static let mutedGlyphDrop: CGFloat = 3
    private static let trackShadeOpacity = 0.3
    private static let trackSize = CGSize(width: 161, height: 8)
    private static let trackOrigin = CGPoint(x: 20, y: 172)
    private static let cornerRadius: CGFloat = 18
    private static let appearScale = 0.9
    private static let appearScaleGrowth = 0.1

    var body: some View {
        let value = level.value, side = VolumeHUD.classicSize
        let content = ZStack(alignment: .topLeading) {
            Color.clear
            Group {
                switch level.kind {
                case .brightness:
                    Image(systemName: "sun.max")
                        .font(.system(size: Self.brightnessPointSize, weight: .regular))
                        .frame(width: side, height: Self.brightnessFrameHeight)
                case .keyboard:
                    // The old HUD's kBright; at 0 its kBrightOff keeps only the middle bar.
                    Image(systemName: "light.max")
                        .font(.system(size: Self.keyboardPointSize, weight: .regular))
                        .frame(width: side, height: Self.keyboardFrameHeight)
                        .mask(alignment: .top) {
                            let off = value <= 0
                            Rectangle().frame(width: off ? Self.keyboardOffMaskWidth : side, height: side)
                                .offset(y: off ? Self.keyboardOffMaskOffset : 0)
                        }
                case .volume:
                    // The speaker's left edge stays pinned; the slashed one is centred like the old muted glyph.
                    Image(systemName: BannerView.symbol(value))
                        .font(.system(size: Self.volumePointSize, weight: .regular))
                        .frame(width: side, height: Self.volumeFrameHeight, alignment: value <= 0 ? .center : .leading)
                        .offset(x: value <= 0 ? 0 : Self.volumeGlyphLeading, y: value <= 0 ? Self.mutedGlyphDrop : 0)
                }
            }
            .foregroundStyle(.white)
            .contentTransition(.identity)
            .symbolEffect(.bounce.up.byLayer, value: level.bounces)
            Rectangle().fill(.black.opacity(Self.trackShadeOpacity))
                .frame(width: Self.trackSize.width, height: Self.trackSize.height)
                .offset(x: Self.trackOrigin.x, y: Self.trackOrigin.y)
            Cells(fill: level.fill).fill(.white)
                .frame(width: Self.trackSize.width, height: Self.trackSize.height)
                .offset(x: Self.trackOrigin.x, y: Self.trackOrigin.y)
        }
        .opacity(level.progress)
        .frame(width: side, height: side)
        .environment(\.colorScheme, .dark)
        let scale = Self.appearScale + Self.appearScaleGrowth * level.progress
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.clear, in: shape).padding(VolumeHUD.classicMargin).scaleEffect(scale)
        } else {
            content.background(.ultraThinMaterial, in: shape).padding(VolumeHUD.classicMargin).scaleEffect(scale)
        }
    }
}

// Filled from the left in quarter cells.
private struct Cells: Shape {
    var fill: CGFloat
    var animatableData: CGFloat {
        get { fill }
        set { fill = newValue }
    }

    private static let cellCount = 16
    private static let quarterCells: CGFloat = 64
    private static let quartersPerCell: CGFloat = 4
    private static let cellWidth: CGFloat = 9
    private static let cellPitch: CGFloat = 10
    private static let cellHeight: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let filled = (fill * Self.quarterCells).rounded() / Self.quartersPerCell
        for index in 0..<Self.cellCount {
            let width = min(max(filled - CGFloat(index), 0), 1) * Self.cellWidth
            guard width > 0 else { break }
            path.addRect(CGRect(x: rect.minX + 1 + Self.cellPitch * CGFloat(index), y: rect.minY + 1,
                                width: (width * 2).rounded(.down) / 2, height: Self.cellHeight))
        }
        return path
    }
}
