import AppKit
import SwiftUI

/// `Lookout --snapshot <dir>`: renders each tab of the panel to PNG, light and dark, then
/// quits. For checking the design without clicking the menu bar.
@MainActor
enum Snapshot {
    static var dir: URL? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot"), i + 1 < a.count else { return nil }
        return URL(fileURLWithPath: a[i + 1])
    }

    static func run(into dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Monitor.shared.panelOpen = true
        // Let a few samples arrive so CPU figures are real.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated {
                for dark in [false, true] {
                    for tab in Tab.allCases {
                        UserDefaults.standard.set(tab.rawValue, forKey: "tab")
                        render(dark: dark, to: dir.appendingPathComponent("\(tab.rawValue.lowercased())-\(dark ? "dark" : "light").png"))
                    }
                }
                exit(0)
            }
        }
    }

    private static func render(dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: PanelView().background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? framed(rep, dark: dark).representation(using: .png, properties: [:])?.write(to: url)
    }

    /// The panel as it floats under the menu bar: rounded, a soft shadow, a hairline edge,
    /// on a transparent background so it sits well on light and dark pages.
    private static func framed(_ panel: NSBitmapImageRep, dark: Bool) -> NSBitmapImageRep {
        let scale = Double(panel.pixelsWide) / max(panel.size.width, 1)
        let pad = 44 * scale, radius = 12 * scale
        let w = Double(panel.pixelsWide), h = Double(panel.pixelsHigh)
        let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w + 2 * pad), pixelsHigh: Int(h + 2 * pad),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        let rect = NSRect(x: pad, y: pad, width: w, height: h)
        let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 26 * scale
        shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.45 : 0.22)
        shadow.set()
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        panel.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        (dark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.12)).setStroke()
        shape.lineWidth = scale
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
        return out
    }
}
