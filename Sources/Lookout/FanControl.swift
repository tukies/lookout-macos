import AppKit
import LookoutCore
import Observation

/// Fan writes go through `lookout-fanctl`, installed once as root with a sudoers rule that
/// allows only that one program. Fans always go back to macOS when Lookout quits, and on
/// launch if a previous run left them fixed. Every hand-back is checked against the SMC,
/// which anyone may read, rather than believed.
@MainActor @Observable
final class FanControl {
    static let shared = FanControl()
    nonisolated static let helperPath = "/Library/PrivilegedHelperTools/lookout-fanctl"
    nonisolated static let sudoersPath = "/etc/sudoers.d/lookout-fanctl"

    typealias Mode = FanRequests.Mode

    private(set) var installed = false
    /// The installed helper is not the version this app was built with.
    private(set) var helperOutdated = false
    private(set) var busy = false
    /// macOS can't control the fans: they are fixed, or its thermal control is locked out.
    private(set) var held = false
    private var requests = FanRequests()
    private var installError: String?
    var mode: Mode { requests.mode }
    var error: String? { installError ?? requests.error }

    /// Helper runs go one at a time, in the order asked for: two overlapping runs could
    /// otherwise finish out of order and leave the fans at the older setting.
    @ObservationIgnored private let helperQueue = DispatchQueue(label: "lookout.fanctl", qos: .userInitiated)
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var lastFinish = Date.distantPast
    nonisolated private static let smc = SMC()

    private init() { if !Demo.enabled { refreshInstalled() } }

    /// Screenshots: show the controls as if the helper were installed, fans fixed at 3,600 rpm.
    func loadDemo() { installed = true; held = true; requests = FanRequests(mode: .fixed(3600)) }

    func refreshInstalled() {
        installed = FileManager.default.isExecutableFile(atPath: Self.helperPath) && FileManager.default.fileExists(atPath: Self.sudoersPath)
        guard installed else { helperOutdated = false; return }
        helperQueue.async {
            // Helpers up to 0.7.0 don't know the command and print nothing.
            let version = Int(Shell.run(Self.helperPath, ["version"], timeout: 5).trimmingCharacters(in: .whitespacesAndNewlines))
            DispatchQueue.main.async { MainActor.assumeIsolated { self.helperOutdated = version != Fans.helperVersion } }
        }
    }

    /// Fixes every fan at a speed, clamped to each fan's own range, or hands them all back.
    func set(_ newMode: Mode) {
        guard installed, !Demo.enabled else { return }
        var commands: [[String]] = []
        if case .fixed(let rpm) = newMode {
            // Whole rpm inside the fan's limits: rounding a fractional limit outward would be refused.
            commands = Monitor.shared.fans.map { ["set", "\($0.index)", "\(Int(min(max(rpm.rounded(), $0.min.rounded(.up)), $0.max.rounded(.down))))"] }
            guard !commands.isEmpty else { return }
        }
        let id = start(newMode)
        helperQueue.async {
            var failure: String?
            for c in commands where failure == nil { failure = Self.sudo(c) }
            // Auto, or a Fixed that failed: some fans may already be fixed, so hand all back.
            if commands.isEmpty { failure = Self.release() } else if failure != nil { _ = Self.release() }
            self.finish(id, failure: failure)
        }
    }

    func reapplyAfterWake() { if case .fixed = mode { set(mode) } }

    /// On launch: fans held by a run that crashed or was force quit go back to macOS.
    func restoreOnLaunch() {
        guard installed, !Demo.enabled, mode == .auto, pending == 0 else { return }
        let id = start(.auto)
        helperQueue.async { self.finish(id, failure: Self.isHeld() ? Self.release() : nil) }
    }

    /// Synchronous so it finishes before the app exits.
    func restoreBeforeQuit() {
        guard installed, requests.needsRelease || pending > 0 else { return }
        // After any run still in flight, so that one cannot fix the fans again behind us.
        helperQueue.sync { _ = Self.release() }
    }

    /// Every sensor reading passes through here, so the panel can tell when something holds
    /// the fans while Lookout is on Auto. It only tells: another fan app may mean to.
    func observe(held: Bool, at time: Date) {
        // A reading from before the last run ended shows the fans as they were.
        if pending == 0, time > lastFinish, self.held != held { self.held = held }
    }

    private func start(_ mode: Mode) -> Int {
        pending += 1
        busy = true
        installError = nil
        return requests.begin(mode)
    }

    nonisolated private func finish(_ id: Int, failure: String?) {
        let held = Self.isHeld()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.pending -= 1
                self.busy = self.pending > 0
                self.lastFinish = Date()
                self.held = held
                self.requests.finish(id, failure: failure, released: !held)
                Monitor.shared.tick()
            }
        }
    }

    nonisolated private static func isHeld() -> Bool { smc.map { Fans.held($0) } ?? false }
    nonisolated private static func release() -> String? { Fans.release(run: { sudo(["auto", "all"]) }, held: isHeld) }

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
            installError = "The helper is missing from the app bundle. Rebuild with scripts/build-app.sh."
            return
        }
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else { installError = "Unexpected user name"; return }
        let script = Self.installScript(source: src, user: user)
        runAdmin(script)
    }

    func uninstall() {
        guard !Demo.enabled else { return }
        // The helper is the only way to hand the fans back, so it goes only once they are.
        if requests.needsRelease || pending > 0 {
            let id = start(.auto)
            helperQueue.async {
                let failure = Self.release()
                self.finish(id, failure: failure)
                if failure == nil { DispatchQueue.main.async { MainActor.assumeIsolated { self.removeHelper() } } }
            }
        } else {
            removeHelper()
        }
    }

    private func removeHelper() {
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
        installError = nil
        let source = "do shell script \"\(shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            let message = (err?[NSAppleScript.errorNumber] as? Int) == -128 ? nil : err?[NSAppleScript.errorMessage] as? String
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.pending -= 1
                    self.busy = self.pending > 0
                    self.installError = message
                    self.refreshInstalled()
                }
            }
        }
    }
}
