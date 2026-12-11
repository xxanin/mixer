// Usage: swift scripts/make-icon.swift Resources/AppIcon.icns [preview.png]
import AppKit

func draw(_ ctx: CGContext, _ size: CGFloat) {
    let unit = size / 1024
    let tile = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 186 * unit, yRadius: 186 * unit).cgPath

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 28 * unit, color: NSColor(white: 0, alpha: 0.35).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.105, blue: 0.12, alpha: 1).cgColor); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let background = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        NSColor(srgbRed: 0.20, green: 0.205, blue: 0.23, alpha: 1).cgColor,
        NSColor(srgbRed: 0.095, green: 0.10, blue: 0.115, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    let coral = NSColor(srgbRed: 1.00, green: 0.42, blue: 0.29, alpha: 1)
    let amber = NSColor(srgbRed: 1.00, green: 0.76, blue: 0.24, alpha: 1)
    let mint = NSColor(srgbRed: 0.31, green: 0.84, blue: 0.66, alpha: 1)
    let colors = [coral, amber, mint]
    let levels: [CGFloat] = [0.42, 0.80, 0.58]
    let bottom = 270 * unit, top = 754 * unit, trackWidth = 34 * unit
    let knobWidth = 132 * unit, knobHeight = 66 * unit
    for index in 0..<3 {
        let x = (512 + CGFloat(index - 1) * 200) * unit
        let y = bottom + (top - bottom) * levels[index]
        let track = CGRect(x: x - trackWidth / 2, y: bottom, width: trackWidth, height: top - bottom)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil))
        ctx.setFillColor(NSColor(white: 1, alpha: 0.09).cgColor); ctx.fillPath()
        let fill = CGRect(x: track.minX, y: bottom, width: trackWidth, height: y - bottom)
        ctx.addPath(CGPath(roundedRect: fill, cornerWidth: trackWidth / 2, cornerHeight: trackWidth / 2, transform: nil))
        ctx.setFillColor(colors[index].cgColor); ctx.fillPath()

        let knob = CGRect(x: x - knobWidth / 2, y: y - knobHeight / 2, width: knobWidth, height: knobHeight)
        let knobPath = CGPath(roundedRect: knob, cornerWidth: knobHeight / 2, cornerHeight: knobHeight / 2, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8 * unit), blur: 20 * unit, color: NSColor(white: 0, alpha: 0.5).cgColor)
        ctx.addPath(knobPath); ctx.setFillColor(NSColor(white: 0.97, alpha: 1).cgColor); ctx.fillPath()
        ctx.restoreGState()
        let grip = CGRect(x: x - 30 * unit, y: y - 5 * unit, width: 60 * unit, height: 10 * unit)
        ctx.addPath(CGPath(roundedRect: grip, cornerWidth: 5 * unit, cornerHeight: 5 * unit, transform: nil))
        ctx.setFillColor(colors[index].cgColor); ctx.fillPath()
    }
    ctx.addPath(shape); ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor); ctx.setLineWidth(3 * unit); ctx.strokePath()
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
