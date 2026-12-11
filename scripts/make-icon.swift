// Renders the app icon: three faders on a graphite squircle.
// Usage: swift scripts/make-icon.swift Resources/AppIcon.icns [preview.png]
import AppKit

func draw(_ ctx: CGContext, _ s: CGFloat) {
    let u = s / 1024
    // macOS icon grid: 824pt tile centered on a 1024 canvas.
    let tile = CGRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 186 * u, yRadius: 186 * u).cgPath

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * u), blur: 28 * u, color: NSColor(white: 0, alpha: 0.35).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.105, blue: 0.12, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        NSColor(srgbRed: 0.20, green: 0.205, blue: 0.23, alpha: 1).cgColor,
        NSColor(srgbRed: 0.095, green: 0.10, blue: 0.115, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    let colors = [
        NSColor(srgbRed: 1.00, green: 0.42, blue: 0.29, alpha: 1),  // coral
        NSColor(srgbRed: 1.00, green: 0.76, blue: 0.24, alpha: 1),  // amber
        NSColor(srgbRed: 0.31, green: 0.84, blue: 0.66, alpha: 1),  // mint
    ]
    let levels: [CGFloat] = [0.42, 0.80, 0.58]
    let bottom = 270 * u, top = 754 * u, trackW = 34 * u
    let knobW = 132 * u, knobH = 66 * u
    for i in 0..<3 {
        let x = (512 + CGFloat(i - 1) * 200) * u
        let y = bottom + (top - bottom) * levels[i]
        let track = CGRect(x: x - trackW / 2, y: bottom, width: trackW, height: top - bottom)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.09).cgColor); ctx.fillPath()
        let fill = CGRect(x: track.minX, y: bottom, width: trackW, height: y - bottom)
        ctx.addPath(CGPath(roundedRect: fill, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil))
        ctx.setFillColor(colors[i].cgColor); ctx.fillPath()

        let knob = CGRect(x: x - knobW / 2, y: y - knobH / 2, width: knobW, height: knobH)
        let knobPath = CGPath(roundedRect: knob, cornerWidth: knobH / 2, cornerHeight: knobH / 2, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8 * u), blur: 20 * u, color: NSColor(white: 0, alpha: 0.5).cgColor)
        ctx.addPath(knobPath); ctx.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor); ctx.fillPath()
        ctx.restoreGState()
        // grip line in the channel color
        let grip = CGRect(x: x - 30 * u, y: y - 5 * u, width: 60 * u, height: 10 * u)
        ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 5 * u, cornerHeight: 5 * u, transform: nil))
        ctx.setFillColor(colors[i].cgColor); ctx.fillPath()
    }
    // hairline highlight on the tile edge
    ctx.addPath(shape); ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor); ctx.setLineWidth(3 * u); ctx.strokePath()
    ctx.restoreGState()
}

func png(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSGraphicsContext.current!.cgContext, CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
if args.count > 2 { try! png(1024).write(to: URL(fileURLWithPath: args[2])) }
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! png(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
    try! png(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", out]
try! iconutil.run(); iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
