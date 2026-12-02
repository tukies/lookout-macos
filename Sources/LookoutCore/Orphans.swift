import Foundation

/// Spots things left running after whatever started them went away: headless and
/// automation browsers, dev servers, watchers and runtimes whose parent shell or script
/// exited. Every GUI app and launchd job also has launchd (pid 1) as parent, so those are
/// ruled out by bundle and by `launchctl list`.
public struct Orphan: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case automationBrowser, devRuntime }
    public let root: Proc
    public let kind: Kind
    /// Every process in the tree, root included.
    public let tree: [Proc]
    /// A hint at who started it: the profile folder, the script, the project folder.
    public let origin: String?
    public var id: Int32 { root.pid }
    public var cpu: Double { tree.reduce(0) { $0 + $1.cpu } }
    public var memory: UInt64 { tree.reduce(0) { $0 + $1.memory } }

    public var title: String {
        switch kind {
        case .automationBrowser: return "Abandoned headless \(root.appName ?? root.name)"
        case .devRuntime: return "\(root.name) left running"
        }
    }
}

public enum OrphanDetector {
    static let automationFlags = ["--headless", "--remote-debugging-port", "--remote-debugging-pipe", "--enable-automation", "--test-type=webdriver", "--marionette"]
    static let runtimes: Set<String> = ["node", "deno", "bun", "python", "python3", "ruby", "java", "php", "esbuild", "vite",
                                        "webpack", "tsc", "tsserver", "nodemon", "chromedriver", "geckodriver", "playwright",
                                        "puppeteer", "cargo", "go", "air", "uvicorn", "gunicorn", "rails", "next-server"]
    /// Services that detach from whatever started them on purpose and stay to be reused:
    /// a parent that has exited is how they are meant to run, not a sign they were left
    /// behind. (watchman isn't in `runtimes` for the same reason.)
    static let daemonMarkers = ["org.gradle.launcher.daemon", "KotlinCompileDaemon", "God Daemon", "--daemon", "--daemonize"]
    /// Folders a throwaway browser profile or scratch script usually lives in.
    static let scratch = ["/var/folders/", "/private/var/folders/", "/tmp/", "/private/tmp/"]

    /// - Parameters:
    ///   - launchdPIDs: pids `launchctl list` reports (agents meant to run on their own).
    ///   - regularApps: pids of apps you opened (NSRunningApplication), never orphans.
    ///   - isRegularApp: the same question asked per pid, only for the few candidates left
    ///     after the cheap checks. Listing every running app's kind is slow.
    ///   - args: reads a process's arguments; only called for candidates.
    public static func find(_ procs: [Proc], me: uid_t = getuid(), launchdPIDs: Set<Int32>, regularApps: Set<Int32> = [],
                            isRegularApp: ((Int32) -> Bool)? = nil, args: (Int32) -> [String]?) -> [Orphan] {
        let byParent = Dictionary(grouping: procs, by: \.ppid)
        func tree(_ p: Proc) -> [Proc] {
            // `visited` guards against a parent cycle from a reused pid.
            var out = [p], queue = [p.pid], visited: Set<Int32> = [p.pid]
            while let pid = queue.popLast() {
                for c in byParent[pid] ?? [] where visited.insert(c.pid).inserted { out.append(c); queue.append(c.pid) }
            }
            return out
        }
        var found: [Orphan] = []
        for p in procs where p.ppid == 1 && p.uid == me && !launchdPIDs.contains(p.pid) && !regularApps.contains(p.pid) {
            let exe = (p.path as NSString).lastPathComponent.lowercased()
            let isBrowser = p.appName != nil || ["chrome", "chromium", "headless_shell", "firefox", "msedge"].contains { exe.contains($0) }
            let isRuntime = runtimes.contains(exe) || runtimes.contains(p.name.lowercased())
            guard isBrowser || isRuntime, isRegularApp?(p.pid) != true, let a = args(p.pid) else { continue }
            if isBrowser, a.contains(where: { arg in automationFlags.contains { arg.hasPrefix($0) } }) {
                let profile = a.first { $0.hasPrefix("--user-data-dir=") }.map { String($0.dropFirst("--user-data-dir=".count)) }
                found.append(Orphan(root: p, kind: .automationBrowser, tree: tree(p), origin: profile.map(describe)))
            } else if isRuntime, !a.contains(where: { arg in daemonMarkers.contains { arg.contains($0) } }) {
                // The script or package it runs: the first argument that looks like a path.
                let script = a.dropFirst().first { $0.hasPrefix("/") || $0.hasSuffix(".js") || $0.hasSuffix(".py") || $0.hasSuffix(".ts") }
                found.append(Orphan(root: p, kind: .devRuntime, tree: tree(p), origin: script.map(describe)))
            }
        }
        return found.sorted { $0.cpu > $1.cpu }
    }

    /// "/var/folders/xy/…/T/marblz-cap-1234" → "temporary folder: marblz-cap-1234".
    static func describe(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        if scratch.contains(where: path.hasPrefix) { return "temporary folder \(last)" }
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// Pids of jobs launchd runs for this user: those are meant to run without a parent.
    public static func launchdPIDs() -> Set<Int32> {
        var out = Set<Int32>()
        for line in Shell.run("/bin/launchctl", ["list"], timeout: 5).split(separator: "\n").dropFirst() {
            if let f = line.split(separator: "\t").first, let pid = Int32(f) { out.insert(pid) }
        }
        return out
    }
}
