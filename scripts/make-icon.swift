// Writes Resources/AppIcon.icon, an Icon Composer icon: a radar sweeping over quiet green
// blips and one amber blip it has just caught. Run from the repo root:
//   swift scripts/make-icon.swift
// scripts/build-app.sh and scripts/release.sh compile it with actool.
import AppKit

let root = URL(fileURLWithPath: "Resources/AppIcon.icon")
let assets = root.appendingPathComponent("Assets")
try? FileManager.default.removeItem(at: root)
try! FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

let size = 1024.0, c = 512.0
let rings = [150.0, 270.0, 390.0]
let edge = 48.0          // leading edge of the sweep, degrees counter-clockwise from 3 o'clock
let trail = 80.0         // how far the fading trail reaches behind it
let blip = (r: 270.0, deg: 60.0)
let dots: [(r: Double, deg: Double)] = [(150, 205), (390, 128), (210, 312)]

func point(_ r: Double, _ deg: Double) -> (x: Double, y: Double) {
    let a = deg * .pi / 180
    return (c + r * cos(a), c - r * sin(a))   // SVG y grows downwards
}

func svg(_ body: String) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
    \(body)
    </svg>
    """
}

func write(_ name: String, _ text: String) {
    try! text.write(to: assets.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

// Rings and crosshair: thin, quiet.
write("rings.svg", svg(
    rings.map { "<circle cx=\"512\" cy=\"512\" r=\"\($0)\" fill=\"none\" stroke=\"#FFFFFF\" stroke-opacity=\"0.2\" stroke-width=\"10\"/>" }.joined(separator: "\n")
    + "\n<line x1=\"112\" y1=\"512\" x2=\"912\" y2=\"512\" stroke=\"#FFFFFF\" stroke-opacity=\"0.08\" stroke-width=\"6\"/>"
    + "\n<line x1=\"512\" y1=\"112\" x2=\"512\" y2=\"912\" stroke=\"#FFFFFF\" stroke-opacity=\"0.08\" stroke-width=\"6\"/>"))

// Leading edge of the sweep.
let e = point(rings.last!, edge)
write("edge.svg", svg("<line x1=\"512\" y1=\"512\" x2=\"\(e.x)\" y2=\"\(e.y)\" stroke=\"#6FF2C2\" stroke-width=\"14\" stroke-linecap=\"round\"/>"))

// Quiet blips: everything normal.
write("dots.svg", svg(dots.map { d in
    let p = point(d.r, d.deg)
    return "<circle cx=\"\(p.x)\" cy=\"\(p.y)\" r=\"17\" fill=\"#6FF2C2\" fill-opacity=\"0.75\"/>"
}.joined(separator: "\n")))

// The one it caught.
let b = point(blip.r, blip.deg)
write("blip.svg", svg("<circle cx=\"\(b.x)\" cy=\"\(b.y)\" r=\"58\" fill=\"#FFB224\"/>"))
// A soft glow behind it, in the radar group, so it reads as "found something".
write("halo.svg", svg("""
<defs><radialGradient id="g"><stop offset="0" stop-color="#FFB224" stop-opacity="0.45"/><stop offset="1" stop-color="#FFB224" stop-opacity="0"/></radialGradient></defs>
<circle cx="\(b.x)" cy="\(b.y)" r="130" fill="url(#g)"/>
"""))
write("hub.svg", svg("<circle cx=\"512\" cy=\"512\" r=\"22\" fill=\"#FFFFFF\"/>"))

// The sweep's fading trail: SVG has no conic gradient, so it is drawn here as a PNG.
let px = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
// CoreGraphics has y up, so angles run counter-clockwise as in `point`.
let steps = 240
for i in 0..<steps {
    let t = Double(i) / Double(steps)
    let a0 = (edge + t * trail) * .pi / 180
    let a1 = (edge + (t + 1 / Double(steps)) * trail + 0.2) * .pi / 180
    let alpha = 0.6 * pow(1 - t, 1.7)
    ctx.setFillColor(NSColor(srgbRed: 0.44, green: 0.95, blue: 0.76, alpha: alpha).cgColor)
    ctx.move(to: CGPoint(x: c, y: c))
    ctx.addArc(center: CGPoint(x: c, y: c), radius: rings.last!, startAngle: a0, endAngle: a1, clockwise: false)
    ctx.closePath()
    ctx.fillPath()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("sweep.png"))

// icon.json: a deep navy plate; radar in the back group, blip and hub in front with glass.
func layer(_ name: String, _ file: String, glass: Bool = false, opacity: Double = 1) -> [String: Any] {
    ["name": name, "image-name": file, "glass": glass, "opacity": opacity]
}
let json: [String: Any] = [
    "fill-specializations": [
        ["value": ["linear-gradient": ["display-p3:0.10,0.15,0.22,1.00000", "display-p3:0.03,0.05,0.08,1.00000"]]],
        ["appearance": "dark", "value": ["linear-gradient": ["display-p3:0.07,0.10,0.15,1.00000", "display-p3:0.01,0.02,0.04,1.00000"]]],
    ],
    "groups": [
        [
            "name": "Front",
            "layers": [layer("hub", "hub.svg", glass: true), layer("blip", "blip.svg", glass: true)],
            "shadow": ["kind": "layer-color", "opacity": 0.5],
            "translucency": ["enabled": false, "value": 0.0],
        ],
        [
            "name": "Radar",
            "layers": [layer("halo", "halo.svg"), layer("edge", "edge.svg"), layer("dots", "dots.svg"), layer("sweep", "sweep.png"), layer("rings", "rings.svg")],
            "shadow": ["kind": "none", "opacity": 0.0],
            "translucency": ["enabled": false, "value": 0.0],
        ],
    ],
    "supported-platforms": ["squares": "shared"],
]
let data = try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
try! data.write(to: root.appendingPathComponent("icon.json"))
print("wrote", root.path)
