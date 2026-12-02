// Writes Resources/AppIcon.icon, an Icon Composer icon: a radar sweeping over quiet blips
// and one orange blip it has just caught. It speaks the panel's colour language: neutral
// for normal, system blue for the accent (the sweep, drawn like the History charts' soft
// fill), and system orange only for the one thing that needs a look. Run from the repo root:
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

// Rings: thin and quiet, like the panel's guides. No crosshair: it only adds noise when small.
write("rings.svg", svg(
    rings.map { "<circle cx=\"512\" cy=\"512\" r=\"\($0)\" fill=\"none\" stroke=\"#FFFFFF\" stroke-opacity=\"0.16\" stroke-width=\"9\"/>" }.joined(separator: "\n")))

// Leading edge of the sweep.
let e = point(rings.last!, edge)
write("edge.svg", svg("<line x1=\"512\" y1=\"512\" x2=\"\(e.x)\" y2=\"\(e.y)\" stroke=\"#6CB8FF\" stroke-width=\"14\" stroke-linecap=\"round\"/>"))

// Quiet blips: everything normal, so neutral, as the panel's meters are.
write("dots.svg", svg(dots.map { d in
    let p = point(d.r, d.deg)
    return "<circle cx=\"\(p.x)\" cy=\"\(p.y)\" r=\"17\" fill=\"#FFFFFF\" fill-opacity=\"0.55\"/>"
}.joined(separator: "\n")))

// The one it caught, in system orange: Lookout's one colour for "needs a look".
let b = point(blip.r, blip.deg)
write("blip.svg", svg("<circle cx=\"\(b.x)\" cy=\"\(b.y)\" r=\"58\" fill=\"#FF9F0A\"/>"))
// A soft glow behind it, in the radar group, so it reads as "found something".
write("halo.svg", svg("""
<defs><radialGradient id="g"><stop offset="0" stop-color="#FF9F0A" stop-opacity="0.4"/><stop offset="1" stop-color="#FF9F0A" stop-opacity="0"/></radialGradient></defs>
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
    let alpha = 0.72 * pow(1 - t, 1.6)
    // System blue, lifted a little so it holds its light on graphite, fading like the soft
    // fill under the History charts.
    ctx.setFillColor(NSColor(srgbRed: 0.16, green: 0.58, blue: 1.0, alpha: alpha).cgColor)
    ctx.move(to: CGPoint(x: c, y: c))
    ctx.addArc(center: CGPoint(x: c, y: c), radius: rings.last!, startAngle: a0, endAngle: a1, clockwise: false)
    ctx.closePath()
    ctx.fillPath()
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("sweep.png"))

// icon.json: a graphite plate, the panel's own neutral; radar in the back group, blip and
// hub in front with glass.
func layer(_ name: String, _ file: String, glass: Bool = false, opacity: Double = 1) -> [String: Any] {
    ["name": name, "image-name": file, "glass": glass, "opacity": opacity]
}
let json: [String: Any] = [
    "fill-specializations": [
        ["value": ["linear-gradient": ["display-p3:0.21,0.22,0.24,1.00000", "display-p3:0.08,0.08,0.09,1.00000"]]],
        ["appearance": "dark", "value": ["linear-gradient": ["display-p3:0.15,0.15,0.17,1.00000", "display-p3:0.03,0.03,0.04,1.00000"]]],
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
