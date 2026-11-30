import Foundation

/// Plain-English notes for processes you are likely to see near the top.
/// Many adapted from System Sentinel's process guide (MIT, Andrew Baker).
public struct Explanation: Equatable, Sendable {
    public enum Verdict: String, Sendable {
        case wait = "Finishes on its own"
        case safe = "Safe to quit"
        case keep = "Don't kill"
        case yours = "Yours"
    }
    public let what: String
    public let verdict: Verdict
}

public enum Explain {
    public static func note(for p: Proc, args: [String]? = nil) -> Explanation? {
        if let n = notes[p.name] { return n }
        if let prefix = prefixes.first(where: { p.name.hasPrefix($0.0) }) { return prefix.1 }
        if let a = p.appName { return appNote(a, p: p, args: args) }
        if ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/bin/", "/Library/Apple/"].contains(where: p.path.hasPrefix) {
            return .init(what: "Part of macOS.", verdict: .keep)
        }
        return nil
    }

    /// Chromium-style helpers say what they are in --type=.
    static func appNote(_ app: String, p: Proc, args: [String]?) -> Explanation? {
        let type = args?.first { $0.hasPrefix("--type=") }.map { String($0.dropFirst(7)) }
        let headless = args?.contains { $0.hasPrefix("--headless") } == true
        let suffix = headless ? " Started headless, by a script or test tool rather than by you." : ""
        switch type {
        case "renderer": return .init(what: "A tab, extension or web view in \(app).\(suffix)", verdict: .yours)
        case "gpu-process":
            let sw = args?.contains { $0.contains("swiftshader") } == true
            return .init(what: sw ? "\(app)'s graphics process, drawing in software on the CPU (SwiftShader). Expensive.\(suffix)"
                                  : "\(app)'s graphics process: draws pages, video and WebGL.\(suffix)", verdict: .yours)
        case "utility": return .init(what: "A \(app) helper: network, audio, storage or similar.\(suffix)", verdict: .yours)
        default:
            // The app itself needs no note; its helpers say whose they are.
            if p.name == app && !headless { return nil }
            return .init(what: p.name == app ? suffix.trimmingCharacters(in: .whitespaces) : "Part of \(app).\(suffix)", verdict: .yours)
        }
    }

    static let prefixes: [(String, Explanation)] = [
        ("mdworker", .init(what: "Spotlight reading a file so search can find it.", verdict: .wait)),
        ("com.apple.WebKit", .init(what: "A web page in Safari, Mail or another app's web view.", verdict: .yours)),
        ("com.apple.Virtualization", .init(what: "A virtual machine: Docker, OrbStack, UTM or Parallels. Look inside the VM, not at the Mac.", verdict: .yours)),
    ]

    static let notes: [String: Explanation] = [
        // Indexing and on-device intelligence
        "mds": .init(what: "Spotlight indexing. Busy after updates, big downloads or new disks.", verdict: .wait),
        "mds_stores": .init(what: "Spotlight's index database, written while indexing.", verdict: .wait),
        "spotlightknowledged": .init(what: "Spotlight building on-device knowledge for search and Siri.", verdict: .wait),
        "corespotlightd": .init(what: "Spotlight indexing app content from Mail, Notes and Messages.", verdict: .wait),
        "mediaanalysisd": .init(what: "Photos analysing faces, scenes and text. Stops when the library is done.", verdict: .wait),
        "photoanalysisd": .init(what: "Photos building People and Memories after imports.", verdict: .wait),
        "knowledgeconstructiond": .init(what: "On-device knowledge for Siri and Apple Intelligence. Heavy after updates.", verdict: .wait),
        "suggestd": .init(what: "Siri Suggestions scanning mail and messages for contacts and events.", verdict: .wait),
        // Sync and updates
        "cloudd": .init(what: "iCloud syncing.", verdict: .wait),
        "bird": .init(what: "iCloud Drive syncing files.", verdict: .wait),
        "fileproviderd": .init(what: "Cloud files in Finder: iCloud Drive, Dropbox, Google Drive.", verdict: .wait),
        "nsurlsessiond": .init(what: "Background downloads for apps and macOS.", verdict: .wait),
        "backupd": .init(what: "Time Machine backing up.", verdict: .wait),
        "softwareupdated": .init(what: "Preparing a macOS update.", verdict: .wait),
        // Security
        "trustd": .init(what: "Checking certificates for apps and websites.", verdict: .wait),
        "syspolicyd": .init(what: "Gatekeeper checking an app the first time it opens.", verdict: .wait),
        "XprotectService": .init(what: "Apple's malware scan, after downloads and updates.", verdict: .wait),
        "tccd": .init(what: "Privacy permissions. Busy means an app keeps asking for access.", verdict: .keep),
        // Core macOS
        "WindowServer": .init(what: "Draws everything on screen. Rises with screen capture, scaled displays and animation.", verdict: .keep),
        "kernel_task": .init(what: "Includes macOS cooling the Mac by holding the CPU back. A symptom: look at what else is busy.", verdict: .keep),
        "launchd": .init(what: "Starts and supervises every other process.", verdict: .keep),
        "coreaudiod": .init(what: "Mixes all sound. High CPU means an audio app or plug-in is busy.", verdict: .keep),
        "logd": .init(what: "System logging. Busy when some process logs heavily.", verdict: .keep),
        "cfprefsd": .init(what: "App settings. Busy means an app is writing settings in a loop.", verdict: .keep),
        "PerfPowerServices": .init(what: "Energy logging. Sometimes gets stuck at high CPU; launchd restarts it if killed.", verdict: .safe),
        "ReportCrash": .init(what: "Writing a crash report. Keeps returning if an app keeps crashing.", verdict: .wait),
        "powerd": .init(what: "Power management: sleep, battery and charging.", verdict: .keep),
        "thermalmonitord": .init(what: "Watches temperatures and decides fan speed and throttling.", verdict: .keep),
        "runningboardd": .init(what: "Tracks which apps are running and how much they may do in the background.", verdict: .keep),
        "Dock": .init(what: "The Dock, Launchpad and Mission Control.", verdict: .safe),
        "Finder": .init(what: "Finder. Relaunches itself if quit.", verdict: .safe),
        "ControlCenter": .init(what: "The menu bar's Control Center.", verdict: .safe),
        "replayd": .init(what: "Screen recording. Busy while an app records or shares the screen.", verdict: .yours),
        "screencapture": .init(what: "The screenshot command. Reappearing means something screenshots in a loop.", verdict: .safe),
        // Developer tools
        "node": .init(what: "A Node.js program: a dev server, build tool, language server or CLI.", verdict: .yours),
        "claude": .init(what: "A Claude Code session, one per terminal.", verdict: .yours),
        "swift-frontend": .init(what: "Compiling Swift. Stops when the build ends.", verdict: .yours),
        "clang": .init(what: "Compiling C or Objective-C. Stops when the build ends.", verdict: .yours),
        "SourceKitService": .init(what: "Xcode's code completion and indexing.", verdict: .yours),
        "Simulator": .init(what: "The iOS Simulator app.", verdict: .yours),
        "launchd_sim": .init(what: "A running iOS Simulator device. Shut it down in Simulator to free memory.", verdict: .yours),
        "docker": .init(what: "Docker's command-line tool.", verdict: .yours),
        "watchman": .init(what: "File watcher used by React Native and Jest.", verdict: .yours),
    ]
}
