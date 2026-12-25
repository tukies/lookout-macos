import Foundation
import SQLite3

/// Per-minute history in SQLite: one row per process executable per minute it was active,
/// plus one row per minute for the whole Mac. Written once a minute in one transaction.
public final class History: @unchecked Sendable {
    public struct Baseline: Equatable, Sendable {
        /// Minutes of history behind it.
        public let minutes: Int
        public let median: Double
        public let p95: Double

        public init(minutes: Int, median: Double, p95: Double) { self.minutes = minutes; self.median = median; self.p95 = p95 }
    }

    public struct SystemRow: Equatable, Sendable {
        public let at: Date
        public let cpu: Double
        public let memUsed: UInt64
        public let fanRPM: Double?
        public let temp: Double?

        public init(at: Date, cpu: Double, memUsed: UInt64, fanRPM: Double?, temp: Double?) {
            self.at = at; self.cpu = cpu; self.memUsed = memUsed; self.fanRPM = fanRPM; self.temp = temp
        }
    }

    private var db: OpaquePointer?
    private let lock = NSLock()
    /// The History tab's reads can take seconds over a week of rows. They have their own
    /// connection and lock (WAL lets both work at once), so they never hold up sampling or
    /// `baseline`, which the main thread asks for.
    private var reader: OpaquePointer?
    private let readLock = NSLock()
    /// Rows below this CPU (percent of one core) are not stored unless memory is large.
    public static let minCPU = 0.5
    public static let minMemory: UInt64 = 200 << 20
    public static let keepDays = 30.0

    // The minute being collected.
    private var minute: Int64 = 0
    private var acc: [String: (name: String, cpuDt: Double, dt: Double, mem: UInt64)] = [:]
    private var sys: (cpuDt: Double, dt: Double, mem: UInt64, fan: Double?, temp: Double?) = (0, 0, 0, nil, nil)
    private var cache: [String: (at: Date, value: Baseline?)] = [:]
    private var lastPrune = Date.distantPast

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw NSError(domain: "History", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot open \(url.path)"]) }
        exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        exec("""
        CREATE TABLE IF NOT EXISTS proc_minute (key TEXT NOT NULL, m INTEGER NOT NULL, name TEXT NOT NULL,
            cpu REAL NOT NULL, mem INTEGER NOT NULL, PRIMARY KEY (key, m)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS proc_minute_m ON proc_minute (m);
        CREATE TABLE IF NOT EXISTS sys_minute (m INTEGER PRIMARY KEY, cpu REAL NOT NULL, mem INTEGER NOT NULL,
            fan REAL, temp REAL);
        """)
        guard sqlite3_open_v2(url.path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(reader); sqlite3_close(db)
            throw NSError(domain: "History", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot read \(url.path)"])
        }
        sqlite3_busy_timeout(reader, 2000)
    }

    deinit { flush(); sqlite3_close(reader); sqlite3_close(db) }

    /// Adds a sample that stands for `dt` seconds.
    public func record(_ procs: [Proc], machineCPU: Double, memUsed: UInt64, fanRPM: Double?, temp: Double?, dt: Double, at now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let m = Int64(now.timeIntervalSince1970 / 60)
        if m != minute { flushLocked(reset: true); minute = m }
        for p in procs {
            // Several processes share a key (every Chrome helper): CPU adds up, memory too.
            var a = acc[p.key] ?? (p.name, 0, 0, 0)
            a.cpuDt += p.cpu * dt
            acc[p.key] = a
        }
        // Memory: the largest per-minute total of the executable's processes.
        var memNow: [String: UInt64] = [:]
        for p in procs { memNow[p.key, default: 0] += p.memory }
        for (k, bytes) in memNow {
            guard var a = acc[k] else { continue }
            a.mem = max(a.mem, bytes)
            acc[k] = a
        }
        sys.cpuDt += machineCPU * dt
        sys.dt += dt
        sys.mem = max(sys.mem, memUsed)
        if let fanRPM { sys.fan = max(sys.fan ?? 0, fanRPM) }
        if let temp { sys.temp = max(sys.temp ?? 0, temp) }
    }

    /// Writes the minute so far. The minute keeps collecting: its row is rewritten, complete,
    /// when the minute ends, so a mid-minute flush loses nothing.
    public func flush() { lock.lock(); flushLocked(reset: false); lock.unlock() }

    private func flushLocked(reset: Bool) {
        guard minute != 0, sys.dt > 0 else {
            if reset { acc = [:]; sys = (0, 0, 0, nil, nil) }
            return
        }
        let span = sys.dt
        exec("BEGIN")
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO proc_minute (key, m, name, cpu, mem) VALUES (?, ?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK {
            for (key, a) in acc {
                let cpu = a.cpuDt / span
                guard cpu >= Self.minCPU || a.mem >= Self.minMemory else { continue }
                sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, minute)
                sqlite3_bind_text(stmt, 3, a.name, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(stmt, 4, cpu)
                sqlite3_bind_int64(stmt, 5, Int64(a.mem))
                sqlite3_step(stmt)
                sqlite3_reset(stmt)
            }
        }
        sqlite3_finalize(stmt)
        if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO sys_minute (m, cpu, mem, fan, temp) VALUES (?, ?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, minute)
            sqlite3_bind_double(stmt, 2, sys.cpuDt / span)
            sqlite3_bind_int64(stmt, 3, Int64(sys.mem))
            if let f = sys.fan { sqlite3_bind_double(stmt, 4, f) } else { sqlite3_bind_null(stmt, 4) }
            if let t = sys.temp { sqlite3_bind_double(stmt, 5, t) } else { sqlite3_bind_null(stmt, 5) }
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        exec("COMMIT")
        if reset {
            acc = [:]
            sys = (0, 0, 0, nil, nil)
        }
        if Date().timeIntervalSince(lastPrune) > 86_400 {
            lastPrune = Date()
            let cutoff = Int64(Date().timeIntervalSince1970 / 60 - Self.keepDays * 1440)
            exec("DELETE FROM proc_minute WHERE m < \(cutoff); DELETE FROM sys_minute WHERE m < \(cutoff);")
        }
    }

    /// The executable's usual CPU over the last week, from minutes it was active.
    /// Cached for an hour per executable.
    public func baseline(_ key: String, now: Date = Date()) -> Baseline? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key], now.timeIntervalSince(c.at) < 3600 { return c.value }
        let since = Int64(now.timeIntervalSince1970 / 60) - 7 * 1440
        var values: [Double] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT cpu FROM proc_minute WHERE key = ? AND m >= ? ORDER BY cpu", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 2, since)
            while sqlite3_step(stmt) == SQLITE_ROW { values.append(sqlite3_column_double(stmt, 0)) }
        }
        sqlite3_finalize(stmt)
        let b = Self.baseline(sorted: values)
        cache[key] = (now, b)
        return b
    }

    static func baseline(sorted v: [Double]) -> Baseline? {
        guard !v.isEmpty else { return nil }
        func q(_ f: Double) -> Double { v[min(v.count - 1, Int(Double(v.count - 1) * f))] }
        return Baseline(minutes: v.count, median: q(0.5), p95: q(0.95))
    }

    /// Whole-Mac rows since `since`, oldest first.
    public func system(since: Date) -> [SystemRow] {
        readLock.lock(); defer { readLock.unlock() }
        var rows: [SystemRow] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(reader, "SELECT m, cpu, mem, fan, temp FROM sys_minute WHERE m >= ? ORDER BY m", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, Int64(since.timeIntervalSince1970 / 60))
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(SystemRow(at: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) * 60),
                                      cpu: sqlite3_column_double(stmt, 1), memUsed: UInt64(sqlite3_column_int64(stmt, 2)),
                                      fanRPM: sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 3),
                                      temp: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 4)))
            }
        }
        sqlite3_finalize(stmt)
        return rows
    }

    /// The heaviest executables by average CPU since `since`, averaged over the minutes
    /// Lookout was recording: time asleep, or before it was installed, doesn't dilute it.
    public func top(since: Date, limit: Int = 10) -> [(name: String, key: String, avgCPU: Double, minutes: Int)] {
        readLock.lock(); defer { readLock.unlock() }
        let from = Int64(since.timeIntervalSince1970 / 60)
        var out: [(String, String, Double, Int)] = []
        var stmt: OpaquePointer?
        var span = 1.0
        if sqlite3_prepare_v2(reader, "SELECT COUNT(*) FROM sys_minute WHERE m >= ?", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, from)
            if sqlite3_step(stmt) == SQLITE_ROW { span = max(1.0, Double(sqlite3_column_int64(stmt, 0))) }
        }
        sqlite3_finalize(stmt)
        stmt = nil
        let sql = "SELECT key, MAX(name), SUM(cpu), COUNT(*) FROM proc_minute WHERE m >= ? GROUP BY key ORDER BY SUM(cpu) DESC LIMIT ?"
        if sqlite3_prepare_v2(reader, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, from)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append((String(cString: sqlite3_column_text(stmt, 1)), String(cString: sqlite3_column_text(stmt, 0)),
                            sqlite3_column_double(stmt, 2) / span, Int(sqlite3_column_int(stmt, 3))))
            }
        }
        sqlite3_finalize(stmt)
        return out
    }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A span of whole-Mac history made ready to draw: averaged into few enough points for a
/// chart, with the figures beside it taken from every minute. A week's points stand for 40
/// minutes each, so a peak read off them would miss any short one.
public struct HistorySummary: Equatable, Sendable {
    public let points: [History.SystemRow]
    public let averageCPU: Double
    public let peakCPU: Double
    public let peakTemp: Double?

    public init(_ rows: [History.SystemRow], maxPoints: Int = 240) {
        let step = max(1, (rows.count + maxPoints - 1) / maxPoints)
        points = stride(from: 0, to: rows.count, by: step).map { i in
            let s = rows[i..<min(rows.count, i + step)]
            let temps = s.compactMap(\.temp)
            return History.SystemRow(at: s.first!.at, cpu: s.map(\.cpu).reduce(0, +) / Double(s.count),
                                     memUsed: s.map(\.memUsed).max() ?? 0, fanRPM: s.compactMap(\.fanRPM).max(),
                                     temp: temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count))
        }
        averageCPU = rows.isEmpty ? 0 : rows.map(\.cpu).reduce(0, +) / Double(rows.count)
        peakCPU = rows.map(\.cpu).max() ?? 0
        peakTemp = rows.compactMap(\.temp).max()
    }
}

/// Decides when a process is running above its own usual: three straight minutes over
/// both a floor and well over its 95th percentile. Without enough history it only flags
/// a process that keeps a core or more busy for five minutes.
public struct Watchdog: Sendable {
    public struct Alert: Equatable, Sendable, Identifiable {
        public enum Reason: Equatable, Sendable { case aboveUsual(History.Baseline), sustainedNoHistory }
        public let key: String
        public let name: String
        public let cpu: Double
        public let reason: Reason
        public var id: String { key }

        public init(key: String, name: String, cpu: Double, reason: Reason) { self.key = key; self.name = name; self.cpu = cpu; self.reason = reason }
    }

    public static let floor = 20.0
    public static let minHistory = 240
    public static let minutesAbove = 3
    public static let noHistoryCPU = 90.0
    public static let noHistoryMinutes = 5

    /// Recent per-minute averages per executable, newest last.
    private var recent: [String: [Double]] = [:]
    private var names: [String: String] = [:]
    private var acc: [String: Double] = [:]
    private var accDt = 0.0
    private var minute: Int64 = 0

    public init() {}

    public static func threshold(_ b: History.Baseline?) -> Double? {
        guard let b, b.minutes >= minHistory else { return nil }
        return max(floor, b.p95 * 1.5 + 10)
    }

    /// Feed every sample; returns the alerts standing after the latest full minute.
    public mutating func feed(_ procs: [Proc], dt: Double, at now: Date = Date(),
                              baseline: (String) -> History.Baseline?) -> [Alert]? {
        let m = Int64(now.timeIntervalSince1970 / 60)
        var result: [Alert]?
        if m != minute, accDt > 0 {
            for key in Set(acc.keys).union(recent.keys) {
                var r = recent[key] ?? []
                r.append((acc[key] ?? 0) / accDt)
                if r.count > Self.noHistoryMinutes { r.removeFirst(r.count - Self.noHistoryMinutes) }
                recent[key] = r.allSatisfy({ $0 < 1 }) ? nil : r
            }
            acc = [:]; accDt = 0
            // Names are refilled from every sample; keep only those still being tracked.
            names = names.filter { recent[$0.key] != nil }
            result = evaluate(baseline: baseline)
        }
        minute = m
        for p in procs { acc[p.key, default: 0] += p.cpu * dt; names[p.key] = p.name }
        accDt += dt
        return result
    }

    func evaluate(baseline: (String) -> History.Baseline?) -> [Alert] {
        var alerts: [Alert] = []
        for (key, r) in recent {
            let last3 = r.suffix(Self.minutesAbove)
            guard last3.count == Self.minutesAbove, let low = last3.min(), low >= Self.floor else { continue }
            let b = baseline(key)
            if let t = Self.threshold(b), let b {
                if low >= t { alerts.append(Alert(key: key, name: names[key] ?? key, cpu: r.last ?? low, reason: .aboveUsual(b))) }
            } else if r.count >= Self.noHistoryMinutes, r.allSatisfy({ $0 >= Self.noHistoryCPU }) {
                alerts.append(Alert(key: key, name: names[key] ?? key, cpu: r.last ?? low, reason: .sustainedNoHistory))
            }
        }
        return alerts.sorted { $0.cpu > $1.cpu }
    }
}
