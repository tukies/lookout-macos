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
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
