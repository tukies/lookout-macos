import Darwin
import Foundation

/// One process at one moment.
public struct Proc: Equatable, Sendable, Identifiable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: uid_t
    public let name: String
    /// Full executable path when the system gives one.
    public let path: String
    /// nil for root processes until the first `ps` pass fills it in.
    public var started: Date?
    /// Percent of one core over the last interval (100 = one full core).
    public var cpu: Double
    /// Bytes: phys_footprint (what Activity Monitor calls Memory) for your own processes,
    /// resident size from `ps` for processes owned by root or other users.
    public var memory: UInt64
    /// False when the numbers come from the slower `ps` pass (root and other users).
    public var direct: Bool
    public var id: Int32 { pid }

    public init(pid: Int32, ppid: Int32, uid: uid_t, name: String, path: String, started: Date?, cpu: Double, memory: UInt64, direct: Bool) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.name = name; self.path = path
        self.started = started; self.cpu = cpu; self.memory = memory; self.direct = direct
    }

    /// What history and baselines are keyed on: the executable, so every Chrome helper shares one.
    public var key: String { path.isEmpty ? name : path }

    /// Ending it ends your login session: loginwindow runs as you, and killing it logs you
    /// out on the spot with no chance to save. Never offered Quit or Force Quit.
    public var isSessionCritical: Bool {
        name == "loginwindow" || path.hasPrefix("/System/Library/CoreServices/loginwindow.app/")
    }

    /// The .app this process belongs to, by its path: "Google Chrome" for every Chrome helper.
    public var appName: String? {
        guard let r = path.range(of: ".app/", options: .caseInsensitive) else { return nil }
        let bundle = path[..<r.lowerBound]
        return bundle.split(separator: "/").last.map(String.init)
    }
}

/// Reads every process cheaply. Your own processes come straight from the kernel
/// (`proc_pid_rusage`, one call each). macOS refuses that call for root and other users'
/// processes, so those come from one `ps` run, done less often.
public final class ProcessSampler: @unchecked Sendable {
    private struct Prev { let cpuTime: UInt64; let at: UInt64; let start: UInt64 }
    private var prev: [Int32: Prev] = [:]
    private var psPrev: [Int32: (cpuSeconds: Double, at: Date)] = [:]
    private var psStarted: [Int32: Date] = [:]
    private var psLast: (at: Date, rows: [Int32: (cpu: Double, rss: UInt64)])?
    private var names: [Int32: (start: UInt64, short: String, name: String, path: String)] = [:]
    private let me = getuid()

    public init() {
    }

    /// - Parameter psEvery: how stale the `ps` figures for root processes may be, in seconds.
    public func sample(psEvery: TimeInterval) -> [Proc] {
        let now = mach_absolute_time()
        let wall = Date()
        let pids = Self.allPIDs()
        var out: [Proc] = []
        out.reserveCapacity(pids.count)
        var seen = Set<Int32>()
        var needPS = false

        for pid in pids where pid > 0 {
            var bsd = proc_bsdinfo()
            var ppid: Int32, uid: uid_t, start: UInt64, started: Date?
            var shortName = ""
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size) {
                ppid = Int32(bsd.pbi_ppid); uid = bsd.pbi_uid
                start = UInt64(bsd.pbi_start_tvsec) * 1_000_000 + UInt64(bsd.pbi_start_tvusec)
                started = Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) / 1e6)
                var n = bsd.pbi_name
                shortName = withUnsafeBytes(of: &n) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if shortName.isEmpty { var c = bsd.pbi_comm; shortName = withUnsafeBytes(of: &c) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
            } else {
                // Root and other users' processes: the short form is all macOS gives out.
                var sh = proc_bsdshortinfo()
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &sh, Int32(MemoryLayout<proc_bsdshortinfo>.size)) == Int32(MemoryLayout<proc_bsdshortinfo>.size) else { continue }
                ppid = Int32(sh.pbsi_ppid); uid = sh.pbsi_uid; start = 0; started = psStarted[pid]
                var c = sh.pbsi_comm
                shortName = withUnsafeBytes(of: &c) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            }
            seen.insert(pid)
            let (name, path) = identity(pid, shortName, start: start)
            var info = Proc(pid: pid, ppid: ppid, uid: uid, name: name, path: path, started: started,
                                   cpu: 0, memory: 0, direct: true)
            var ru = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0
            if ok {
                let cpuTime = ru.ri_user_time + ru.ri_system_time
                // Same pid, different start time: a new process, not a continuation.
                if let p = prev[pid], p.start == start, now > p.at, cpuTime >= p.cpuTime {
                    info.cpu = Double(cpuTime - p.cpuTime) / Double(now - p.at) * 100
                }
                prev[pid] = Prev(cpuTime: cpuTime, at: now, start: start)
                info.memory = ru.ri_phys_footprint
            } else {
                info.direct = false
                needPS = true
            }
            out.append(info)
        }
        prev = prev.filter { seen.contains($0.key) }
        names = names.filter { seen.contains($0.key) }

        if needPS {
            if psLast == nil || wall.timeIntervalSince(psLast!.at) >= psEvery - 0.5 { runPS(at: wall) }
            if let rows = psLast?.rows {
                for n in out.indices where !out[n].direct {
                    if let r = rows[out[n].pid] { out[n].cpu = r.cpu; out[n].memory = r.rss }
                    if out[n].started == nil { out[n].started = psStarted[out[n].pid] }
                }
            }
        }
        return out
    }

    /// Exact CPU for processes the kernel will not describe to us: `ps`'s cumulative CPU time,
    /// differenced between runs. (`ps`'s own %cpu is a decaying average that lags.)
    private func runPS(at now: Date) {
        let text = Shell.run("/bin/ps", ["-axo", "pid=,time=,rss=,etime="], timeout: 5)
        var rows: [Int32: (cpu: Double, rss: UInt64)] = [:]
        var next: [Int32: (cpuSeconds: Double, at: Date)] = [:]
        var started: [Int32: Date] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, let pid = Int32(f[0]), let secs = Self.cpuSeconds(f[1]), let rss = UInt64(f[2]) else { continue }
            next[pid] = (secs, now)
            if f.count >= 4, let up = Self.cpuSeconds(f[3]) { started[pid] = now.addingTimeInterval(-up) }
            var cpu = 0.0
            if let p = psPrev[pid], now > p.at, secs >= p.cpuSeconds { cpu = (secs - p.cpuSeconds) / now.timeIntervalSince(p.at) * 100 }
            rows[pid] = (cpu, rss * 1024)
        }
        psPrev = next
        psStarted = started
        psLast = (now, rows)
    }

    /// "1:02.35" or "1:01:02.35" or "2-01:01:02" to seconds.
    static func cpuSeconds<S: StringProtocol>(_ s: S) -> Double? {
        var days = 0.0
        var rest = Substring(s)
        if let dash = rest.firstIndex(of: "-") { days = Double(rest[..<dash]) ?? 0; rest = rest[rest.index(after: dash)...] }
        let parts = rest.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! } + days * 86_400
    }

    private func identity(_ pid: Int32, _ short: String, start: UInt64) -> (String, String) {
        // Without a start time (root processes) the short name is the only sign of a reused pid.
        if let c = names[pid], c.start == start, c.short == short, !c.path.isEmpty || start == 0 { return (c.name, c.path) }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let path = proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : ""
        var name = short
        // The kernel truncates names (16 or 32 bytes); the path's last part is the full one.
        if let last = path.split(separator: "/").last, last.hasPrefix(name) || name.count >= 15 || name.isEmpty { name = String(last) }
        names[pid] = (start, short, name, path)
        return (name, path)
    }

    public static func allPIDs() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return Array(pids.prefix(Int(max(0, got))))
    }

    /// A process's command line. Readable only for your own processes.
    public static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        let argc = buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }  // executable path
        while i < size, buf[i] == 0 { i += 1 }  // padding
        var args: [String] = []
        var start = i
        while i < size, args.count < Int(argc) {
            if buf[i] == 0 { args.append(String(decoding: buf[start..<i], as: UTF8.self)); start = i + 1 }
            i += 1
        }
        return args
    }

    /// Never pid 0 or below (kill would signal a whole process group) and never launchd.
    public func kill(_ pid: Int32, force: Bool) -> Bool { pid > 1 && Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0 }
}

/// Runs a tool and returns its output. Used for `ps` and `launchctl` only.
public enum Shell {
    public static func run(_ tool: String, _ args: [String], timeout: TimeInterval) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}
