import Foundation
import LookoutCore

/// Sample data for `Lookout --snapshot <dir> --demo`: the README's screenshots, without
/// publishing anyone's real process list. It tells the story Lookout exists for: a headless
/// Chrome left behind by a test script, drawing in software at nearly four cores.
enum Demo {
    static var enabled: Bool { CommandLine.arguments.contains("--demo") }

    struct State {
        let processes: [Proc]
        let args: [Int32: [String]]
        let cpu: Double
        let memory: MemoryStats
        let fans: [Fan]
        let temps: (cpu: Double?, gpu: Double?)
        let alerts: [Watchdog.Alert]
    }

    static let me = getuid()
    static let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    static let chromeHelpers = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers"
    static let profile = "/var/folders/7x/k2p9w1/T/e2e-capture-4821"
    static let mds = "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds_stores"

    static func p(_ pid: Int32, _ ppid: Int32, _ name: String, _ path: String, cpu: Double, mb: Double, uid: uid_t = me, hours: Double = 3) -> Proc {
        Proc(pid: pid, ppid: ppid, uid: uid, name: name, path: path, started: Date().addingTimeInterval(-hours * 3600),
             cpu: cpu, memory: UInt64(mb * 1_048_576), direct: uid == me)
    }

    static func state() -> State {
        let GB: UInt64 = 1 << 30
        let procs: [Proc] = [
            p(1, 0, "launchd", "/sbin/launchd", cpu: 0.4, mb: 14, uid: 0, hours: 200),
            p(0, 0, "kernel_task", "", cpu: 6.1, mb: 2900, uid: 0, hours: 200),
            // The abandoned headless Chrome: its parent script has exited.
            p(48210, 1, "Google Chrome", chrome, cpu: 1.8, mb: 212, hours: 2.1),
            p(48231, 48210, "Google Chrome Helper (GPU)", "\(chromeHelpers)/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)", cpu: 376, mb: 388, hours: 2.1),
            p(48236, 48210, "Google Chrome Helper (Renderer)", "\(chromeHelpers)/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)", cpu: 4.2, mb: 164, hours: 2.1),
            p(48233, 48210, "Google Chrome Helper", "\(chromeHelpers)/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", cpu: 0.6, mb: 41, hours: 2.1),
            // A terminal running a build and a dev server.
            p(1201, 1, "Ghostty", "/Applications/Ghostty.app/Contents/MacOS/ghostty", cpu: 3.4, mb: 182, hours: 26),
            p(1240, 1201, "zsh", "/bin/zsh", cpu: 0, mb: 6, hours: 26),
            p(52011, 1240, "swift-build", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-build", cpu: 2.1, mb: 96, hours: 0.02),
            p(52040, 52011, "swift-frontend", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend", cpu: 71, mb: 610, hours: 0.01),
            p(52041, 52011, "swift-frontend", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend", cpu: 64, mb: 540, hours: 0.01),
            p(1302, 1201, "zsh", "/bin/zsh", cpu: 0, mb: 6, hours: 26),
            p(1388, 1302, "node", "/opt/homebrew/bin/node", cpu: 4.8, mb: 236, hours: 5),
            // Spotlight, busier than its usual.
            p(402, 1, "mds_stores", mds, cpu: 31, mb: 120, uid: 0, hours: 200),
            p(398, 1, "WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer", cpu: 12.5, mb: 460, uid: 88, hours: 200),
            p(2210, 1, "Xcode", "/Applications/Xcode.app/Contents/MacOS/Xcode", cpu: 5.2, mb: 1830, hours: 6),
            p(2290, 2210, "SourceKitService", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/sourcekitd.framework/Versions/A/XPCServices/SourceKitService.xpc/Contents/MacOS/SourceKitService", cpu: 8.4, mb: 1240, hours: 6),
            p(3120, 1, "Safari", "/Applications/Safari.app/Contents/MacOS/Safari", cpu: 2.2, mb: 420, hours: 30),
            p(3188, 1, "com.apple.WebKit.WebContent", "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", cpu: 3.6, mb: 690, hours: 30),
            p(3501, 1, "Notion", "/Applications/Notion.app/Contents/MacOS/Notion", cpu: 1.4, mb: 610, hours: 30),
            p(3602, 1, "Obsidian", "/Applications/Obsidian.app/Contents/MacOS/Obsidian", cpu: 0.7, mb: 380, hours: 30),
            p(3710, 1, "Music", "/System/Applications/Music.app/Contents/MacOS/Music", cpu: 1.1, mb: 240, hours: 30),
            p(410, 1, "coreaudiod", "/usr/sbin/coreaudiod", cpu: 2.0, mb: 22, uid: 202, hours: 200),
            p(455, 1, "cloudd", "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd", cpu: 0.9, mb: 48, hours: 200),
        ]
        let args: [Int32: [String]] = [
            48210: [chrome, "--headless=new", "--use-angle=swiftshader", "--remote-debugging-port=0", "--user-data-dir=\(profile)", "about:blank"],
            48231: ["Google Chrome Helper (GPU)", "--type=gpu-process", "--headless=new", "--use-angle=swiftshader", "--user-data-dir=\(profile)"],
            48236: ["Google Chrome Helper (Renderer)", "--type=renderer", "--headless=new", "--user-data-dir=\(profile)"],
            48233: ["Google Chrome Helper", "--type=utility", "--utility-sub-type=network.mojom.NetworkService", "--headless=new"],
            1388: ["node", "/Users/you/code/web/node_modules/.bin/vite", "--port", "5173"],
        ]
        let total = 36 * GB
        let mem = MemoryStats(total: total, app: UInt64(14.2 * Double(GB)), wired: UInt64(3.1 * Double(GB)), compressed: UInt64(1.9 * Double(GB)),
                              cached: UInt64(9.6 * Double(GB)), free: UInt64(7.2 * Double(GB)), swapUsed: 0, swapTotal: 0, pressure: .normal)
        let fans = [Fan(index: 0, rpm: 3610, min: 2317, max: 6800, target: 3600, manual: true),
                    Fan(index: 1, rpm: 3585, min: 2317, max: 6800, target: 3600, manual: true)]
        let alerts = [Watchdog.Alert(key: mds, name: "mds_stores", cpu: 31, reason: .aboveUsual(History.Baseline(minutes: 4200, median: 1.4, p95: 6)))]
        return State(processes: procs, args: args, cpu: 47, memory: mem, fans: fans, temps: (78, 61), alerts: alerts)
    }

    /// A day of whole-Mac history and per-executable minutes: a calm morning, a long build
    /// in the afternoon, and the stuck headless Chrome for the last two hours.
    static func seed(_ h: History, procs: [Proc]) {
        let now = Date()
        let byKey = Dictionary(grouping: procs, by: \.key)
        for m in stride(from: 1440, through: 1, by: -1) {
            let t = now.addingTimeInterval(-Double(m) * 60)
            let hour = Double(m) / 60
            let building = hour > 5 && hour < 7.5
            let stuck = hour < 2.1
            let wave = 0.5 + 0.5 * sin(Double(m) / 47)
            var minute: [Proc] = []
            for (_, group) in byKey {
                for var p in group {
                    switch p.name {
                    case "Google Chrome Helper (GPU)": p.cpu = stuck ? 370 + 12 * wave : 0
                    case "Google Chrome", "Google Chrome Helper", "Google Chrome Helper (Renderer)": p.cpu = stuck ? p.cpu : 0
                    case "swift-frontend": p.cpu = building ? 60 + 30 * wave : 0
                    case "mds_stores": p.cpu = hour < 0.3 ? 31 : 1 + 4 * wave
                    default: p.cpu = max(0, p.cpu * (0.5 + wave))
                    }
                    minute.append(p)
                }
            }
            let cpu = minute.reduce(0) { $0 + $1.cpu }
            h.record(minute, machineCPU: cpu, memUsed: UInt64(17 + 4 * wave) << 30, fanRPM: stuck || building ? 3600 : 0,
                     temp: 46 + min(40, cpu / 12) + 3 * wave, dt: 60, at: t)
        }
        h.flush()
    }
}
