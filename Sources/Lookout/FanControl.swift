import AppKit
import LookoutCore
import Observation

/// Fan writes go through `lookout-fanctl`, installed once as root with a sudoers rule that
/// allows only that one program. Fans always go back to Auto when Lookout quits, and on
/// launch if a previous run left them fixed.
@MainActor @Observable
final class FanControl {
    static let shared = FanControl()
    nonisolated static let helperPath = "/Library/PrivilegedHelperTools/lookout-fanctl"
    nonisolated static let sudoersPath = "/etc/sudoers.d/lookout-fanctl"

    enum Mode: Equatable { case auto, fixed(Double) }

    private(set) var installed = false
    private(set) var mode: Mode = .auto
    private(set) var busy = false
    private(set) var error: String?
    /// Helper runs go one at a time, in the order asked for: two overlapping runs could
    /// otherwise finish out of order and leave the fans at the older setting.
    @ObservationIgnored private let helperQueue = DispatchQueue(label: "lookout.fanctl", qos: .userInitiated)
    @ObservationIgnored private var pending = 0

    private init() { refreshInstalled() }

    /// Screenshots: show the controls as if the helper were installed, fans fixed at 3,600 rpm.
    func loadDemo() { installed = true; mode = .fixed(3600) }

    func refreshInstalled() {
        installed = FileManager.default.isExecutableFile(atPath: Self.helperPath) && FileManager.default.fileExists(atPath: Self.sudoersPath)
    }

    /// Fixes every fan at `rpm`, clamped to each fan's own range by the helper's checks.
    func set(_ newMode: Mode) {
        guard installed else { return }
        mode = newMode
        let fans = Monitor.shared.fans
        let commands: [[String]]
        switch newMode {
        case .auto: commands = [["auto", "all"]]
        // Whole rpm inside the fan's limits: rounding a fractional limit outward would be refused.
        case .fixed(let rpm): commands = fans.map { ["set", "\($0.index)", "\(Int(min(max(rpm.rounded(), $0.min.rounded(.up)), $0.max.rounded(.down))))"] }
        }
        run(commands)
    }

    func reapplyAfterWake() { if case .fixed = mode { set(mode) } }

    /// On launch: a fixed fan we are not managing (a crash, a force quit) goes back to Auto.
    func restoreOnLaunch(_ fans: [Fan]) {
        if installed, mode == .auto, fans.contains(where: \.manual) { run([["auto", "all"]]) }
    }

    /// Synchronous so it finishes before the app exits.
    func restoreBeforeQuit() {
        guard installed, mode != .auto || pending > 0 else { return }
        // After any run still in flight, so that one cannot fix the fans again behind us.
        helperQueue.sync { _ = Self.sudo(["auto", "all"]) }
    }

    private func run(_ commands: [[String]]) {
        pending += 1
        busy = true
        error = nil
        helperQueue.async {
            var failure: String?
            for c in commands {
                if let e = Self.sudo(c) { failure = e; break }
            }
            // Some fans may already be fixed: the panel will say Auto, so make it true.
            if failure != nil, commands.contains(where: { $0.first == "set" }) { _ = Self.sudo(["auto", "all"]) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.pending -= 1
                    self.busy = self.pending > 0
                    self.error = failure
                    if failure != nil { self.mode = .auto }
                    Monitor.shared.tick()
                }
            }
        }
    }

    /// Runs the helper through `sudo -n`; nil on success, else what went wrong.
    nonisolated private static func sudo(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", helperPath] + args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return error.localizedDescription }
        p.waitUntilExit()
        if p.terminationStatus == 0 { return nil }
        let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "The fan helper failed (\(p.terminationStatus))" : msg
    }

    // MARK: Install

    /// Copies the helper from the app bundle to /Library/PrivilegedHelperTools and adds a
    /// sudoers rule for it alone. macOS asks for an administrator password.
    func install() {
        guard let src = Bundle.main.url(forResource: "lookout-fanctl", withExtension: nil)?.path else {
            error = "The helper is missing from the app bundle. Rebuild with scripts/build-app.sh."
            return
        }
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else { error = "Unexpected user name"; return }
        let script = Self.installScript(source: src, user: user)
        runAdmin(script)
    }

    func uninstall() {
        if mode != .auto { restoreBeforeQuit(); mode = .auto }
        runAdmin("rm -f '\(Self.sudoersPath)' '\(Self.helperPath)'")
    }

    nonisolated static func installScript(source: String, user: String) -> String {
        let q = source.replacingOccurrences(of: "'", with: "'\\''")
        return """
        set -e; \
        install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools; \
        install -o root -g wheel -m 755 '\(q)' '\(helperPath)'; \
        T=$(mktemp); \
        printf '%s ALL=(root) NOPASSWD: \(helperPath)\\n' '\(user)' > "$T"; \
        /usr/sbin/visudo -cf "$T" >/dev/null; \
        install -o root -g wheel -m 440 "$T" '\(sudoersPath)'; \
        rm -f "$T"
        """
    }

    private func runAdmin(_ shell: String) {
        pending += 1
        busy = true
        error = nil
        let source = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            let message = (err?[NSAppleScript.errorNumber] as? Int) == -128 ? nil : err?[NSAppleScript.errorMessage] as? String
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.pending -= 1
                    self.busy = self.pending > 0
                    self.error = message
                    self.refreshInstalled()
                }
            }
        }
    }
}
