import AppKit
import LookoutCore
import SwiftUI

enum Fmt {
    /// Percent of one core: "4%", "0.3%", "240%".
    static func cpu(_ v: Double) -> String {
        v >= 10 ? "\(Int(v.rounded()))%" : v >= 0.05 ? String(format: "%.1f%%", v) : "0%"
    }

    static func bytes(_ b: UInt64) -> String {
        let g = Double(b) / 1_073_741_824
        if g >= 0.98 { return String(format: g >= 10 ? "%.0f GB" : "%.1f GB", g) }
        let m = Double(b) / 1_048_576
        return m >= 1 ? "\(Int(m.rounded())) MB" : "\(b / 1024) KB"
    }

    static func ago(_ d: Date?) -> String {
        guard let d else { return "unknown" }
        let s = Date().timeIntervalSince(d)
        switch s {
        case ..<60: return "\(Int(s)) s"
        case ..<3600: return "\(Int(s / 60)) min"
        case ..<86_400: return String(format: "%d h %d min", Int(s / 3600), Int(s.truncatingRemainder(dividingBy: 3600) / 60))
        default: return "\(Int(s / 86_400)) d \(Int(s.truncatingRemainder(dividingBy: 86_400) / 3600)) h"
        }
    }

    static func rpm(_ v: Double) -> String { "\((Int((v / 10).rounded()) * 10).formatted()) rpm" }

    /// "19 GB" → ("19", "GB"), so a figure and its unit can be set at different sizes.
    static func split(_ s: String) -> (value: String, unit: String) {
        guard let space = s.lastIndex(of: " ") else { return (s, "") }
        return (String(s[..<space]), String(s[s.index(after: space)...]))
    }
}

extension Color {
    /// One warm colour for "needs a look", one for "critical". Everything else stays neutral.
    static let attention = Color.orange
    static let critical = Color.red

    static func load(_ cpu: Double) -> Color { cpu >= 80 ? .critical : cpu >= 30 ? .attention : .secondary }
}

/// App icons by bundle path, loaded once.
@MainActor
enum Icons {
    private static var cache: [String: NSImage] = [:]

    /// Part of macOS rather than something you installed: drawn with a gear, not a terminal.
    static func isSystem(_ p: Proc) -> Bool {
        p.uid != getuid() || p.path.isEmpty || ["/System/", "/usr/", "/sbin/", "/Library/Apple/"].contains(where: p.path.hasPrefix)
    }

    static func icon(for p: Proc) -> NSImage? {
        guard let r = p.path.range(of: ".app/", options: .caseInsensitive) else { return nil }
        let bundle = String(p.path[..<r.upperBound].dropLast())
        if let i = cache[bundle] { return i }
        let i = NSWorkspace.shared.icon(forFile: bundle)
        i.size = NSSize(width: 32, height: 32)
        cache[bundle] = i
        return i
    }
}
