// Draws Resources/AppIcon.icns: a dark rounded square with a gauge needle and a soft glow.
// Run: swift scripts/make-icon.swift
import AppKit

func draw(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // Apple's icon grid: the shape fills ~80% of the canvas.
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.19, alpha: 1),
                        NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.08, alpha: 1)])!.draw(in: shape, angle: -90)
    let c = NSPoint(x: s / 2, y: s * 0.43)
    let r = rect.width * 0.32
    // Track.
    let track = NSBezierPath()
    track.appendArc(withCenter: c, radius: r, startAngle: 200, endAngle: -20, clockwise: true)
    track.lineWidth = s * 0.055
    track.lineCapStyle = .round
    NSColor(white: 1, alpha: 0.14).setStroke()
    track.stroke()
    // Value arc: calm green into amber.
    let arc = NSBezierPath()
    arc.appendArc(withCenter: c, radius: r, startAngle: 200, endAngle: 70, clockwise: true)
    arc.lineWidth = s * 0.055
    arc.lineCapStyle = .round
    NSColor(calibratedRed: 0.36, green: 0.85, blue: 0.62, alpha: 1).setStroke()
    arc.stroke()
    // Needle.
    let angle = 70.0 * Double.pi / 180
    let tip = NSPoint(x: c.x + CGFloat(cos(angle)) * r * 0.82, y: c.y + CGFloat(sin(angle)) * r * 0.82)
    let needle = NSBezierPath()
    needle.move(to: c); needle.line(to: tip)
    needle.lineWidth = s * 0.035
    needle.lineCapStyle = .round
    NSColor.white.setStroke()
    needle.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - s * 0.04, y: c.y - s * 0.04, width: s * 0.08, height: s * 0.08)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(base * scale).representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
try! draw(1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lookout-icon-preview.png"))
print("wrote", out.path)
