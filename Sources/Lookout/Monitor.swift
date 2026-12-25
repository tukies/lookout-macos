import AppKit
import LookoutCore
import Observation
@preconcurrency import UserNotifications

/// Everything the panel shows. Sampling runs on one background queue; the main actor only
/// receives finished results. With the panel closed it samples every 10 s and draws nothing
/// but the menu bar label; open, every 2 s.
@MainActor @Observable
final class Monitor {
    static let shared = Monitor()

    // What the views read.
    private(set) var processes: [Proc] = []
    private(set) var cpu = 0.0
    private(set) var memory = MemoryStats.read()
    private(set) var fans: [Fan] = []
    private(set) var temps: (cpu: Double?, gpu: Double?) = (nil, nil)
    private(set) var orphans: [Orphan] = []
    private(set) var alerts: [Watchdog.Alert] = []
    private(set) var args: [Int32: [String]] = [:]
    let cores = CPUStats().cores
    var panelOpen = false {
        didSet {
            guard panelOpen != oldValue else { return }
            // The averages stopped when the panel closed; don't blend new readings into old ones.
            // Arguments are cached per pid, and a pid may have been reused since: read them again.
            if panelOpen { smoother = Smoother(tau: 6); args = [:] }
            reschedule()
            if panelOpen { tick() }
        }
    }

    // Settings.
    var openInterval: Double = 2
    var closedInterval: Double = 10
    @ObservationIgnored var dismissed = Set<String>()

    @ObservationIgnored private let queue = DispatchQueue(label: "lookout.sample", qos: .utility)
    @ObservationIgnored private let sampler = ProcessSampler()
    @ObservationIgnored private let cpuStats = CPUStats()
    @ObservationIgnored private let sensors = Sensors()
    @ObservationIgnored let history: History?
    @ObservationIgnored private var watchdog = Watchdog()
    @ObservationIgnored private var smoother = Smoother(tau: 6)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var lastOrphanScan = Date.distantPast
    @ObservationIgnored private var lastSensors = Date.distantPast
    @ObservationIgnored private var launchd = Set<Int32>()
    @ObservationIgnored private var notified = Set<String>()

    static var dataDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lookout")
    }

    private init() {
        if Demo.enabled {
            // Sample data only: a throwaway database, no sampling, nothing real shown.
            history = try? History(url: FileManager.default.temporaryDirectory.appendingPathComponent("lookout-demo-\(UUID().uuidString).sqlite"))
            loadDemo()
            return
        }
        history = try? History(url: Self.dataDir.appendingPathComponent("history.sqlite"))
        tick()
        reschedule()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in FanControl.shared.reapplyAfterWake() }
        }
    }

    private func reschedule() {
        if Demo.enabled { return }
        timer?.invalidate()
        let every = panelOpen ? openInterval : closedInterval
        let t = Timer(timeInterval: every, repeats: true) { _ in Task { @MainActor in Monitor.shared.tick() } }
        // Generous tolerance lets macOS batch our wakeups with others.
        t.tolerance = every * 0.2
        // Common modes: a default-mode timer stops while a menu is open or a slider is dragged.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick() {
        guard !busy, !Demo.enabled else { return }
        busy = true
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastTick), 0.5), 120)
        lastTick = now
        let open = panelOpen
        let wantSensors = open || now.timeIntervalSince(lastSensors) >= 30
        let wantOrphans = now.timeIntervalSince(lastOrphanScan) >= (open ? 10 : 60)
        if wantSensors { lastSensors = now }
        if wantOrphans { lastOrphanScan = now }
        let known = launchd

        let cores = Double(self.cores)
        queue.async { [sampler, cpuStats, sensors, history] in
            let procs = sampler.sample(psEvery: open ? 10 : 60)
            let machine = cpuStats.read()
            let mem = MemoryStats.read()
            var fans: [Fan]? = nil
            var temps: (cpu: Double?, gpu: Double?)? = nil
            var held: Bool? = nil
            let sensedAt = Date()
            if wantSensors { (fans, temps, held) = sensors.read() }
            var launchdNow: Set<Int32>? = nil
            var orphans: [Orphan]? = nil
            if wantOrphans {
                let l = OrphanDetector.launchdPIDs()
                launchdNow = l
                // An app you opened is never an orphan. Asked per candidate: listing every running
                // app's kind costs ~20 ms, and nearly all are already ruled out by launchd's list.
                orphans = OrphanDetector.find(procs, launchdPIDs: l.isEmpty ? known : l,
                                              isRegularApp: { NSRunningApplication(processIdentifier: $0).map { $0.activationPolicy != .prohibited } ?? false },
                                              args: ProcessSampler.arguments)
            }
            history?.record(procs, machineCPU: machine * cores, memUsed: mem.used,
                            fanRPM: fans?.map(\.rpm).max(), temp: temps?.cpu, dt: dt, at: now)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let held { FanControl.shared.observe(held: held, at: sensedAt) }
                    self.apply(procs: procs, machine: machine, mem: mem, fans: fans, temps: temps, orphans: orphans, launchd: launchdNow, dt: dt, now: now)
                }
            }
        }
    }

    private func apply(procs: [Proc], machine: Double, mem: MemoryStats, fans: [Fan]?, temps: (cpu: Double?, gpu: Double?)?,
                       orphans: [Orphan]?, launchd: Set<Int32>?, dt: Double, now: Date) {
        busy = false
        cpu = machine
        memory = mem
        if let fans { self.fans = fans }
        if let temps { self.temps = temps }
        if let launchd, !launchd.isEmpty { self.launchd = launchd }
        if let orphans {
            // "Ignore until it changes": a dismissal lasts only while the thing is still there.
            let found = Set(orphans.map { "orphan:\($0.root.pid)" })
            dismissed = dismissed.filter { !$0.hasPrefix("orphan:") || found.contains($0) }
            self.orphans = orphans.filter { !dismissed.contains("orphan:\($0.root.pid)") }
            for o in self.orphans where o.cpu >= 5 || now.timeIntervalSince(o.root.started ?? now) > 600 {
                notify(id: "orphan:\(o.root.pid)", title: o.title, body: "\(Fmt.cpu(o.cpu)) CPU, \(Fmt.bytes(o.memory)). Its parent has exited\(o.origin.map { ", from \($0)" } ?? "").")
            }
        }
        if let a = watchdog.feed(procs, dt: dt, at: now, baseline: { [history] in history?.baseline($0) }) {
            let standing = Set(a.map { "alert:\($0.key)" })
            dismissed = dismissed.filter { !$0.hasPrefix("alert:") || standing.contains($0) }
            alerts = a.filter { !dismissed.contains("alert:\($0.key)") }
            for x in alerts {
                switch x.reason {
                case .aboveUsual(let b): notify(id: "alert:\(x.key)", title: "\(x.name) is working harder than usual", body: "\(Fmt.cpu(x.cpu)) for 3 minutes. Usually under \(Fmt.cpu(b.p95)).")
                case .sustainedNoHistory: notify(id: "alert:\(x.key)", title: "\(x.name) is keeping a core busy", body: "\(Fmt.cpu(x.cpu)) for 5 minutes.")
                }
            }
            // Forget notifications for things that have calmed down, so a relapse notifies again.
            let live = Set(alerts.map { "alert:\($0.key)" } + self.orphans.map { "orphan:\($0.root.pid)" })
            notified = notified.filter { live.contains($0) }
        }
        // Only the panel needs the full list; the label needs just the totals.
        if panelOpen {
            // Shown and ranked by a ~6 s average: raw 2 s readings flicker.
            let smooth = smoother.update(Dictionary(uniqueKeysWithValues: procs.map { ($0.pid, $0.cpu) }), dt: dt)
            processes = procs.map { var p = $0; p.cpu = smooth[p.pid] ?? p.cpu; return p }
            let top = procs.sorted { $0.cpu > $1.cpu }.prefix(25).map(\.pid) + procs.sorted { $0.memory > $1.memory }.prefix(15).map(\.pid)
            for pid in top where args[pid] == nil { args[pid] = ProcessSampler.arguments(pid) ?? [] }
            let live = Set(procs.map(\.pid))
            args = args.filter { live.contains($0.key) }
        }
    }

    /// False for processes Lookout will not signal: pid 1 and below, itself, and the ones
    /// that would end your session.
    func canQuit(_ p: Proc) -> Bool { p.pid > 1 && p.pid != getpid() && !p.isSessionCritical }

    func kill(_ p: Proc, force: Bool = false) {
        guard canQuit(p) else { return }
        _ = sampler.kill(p.pid, force: force)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Monitor.shared.lastOrphanScan = .distantPast; Monitor.shared.tick() }
    }

    /// Asks an orphan and everything under it to quit, children first. Only processes that
    /// are still the ones the scan saw (same pid and executable) are signalled.
    func quit(_ orphan: Orphan) {
        let me = getuid()
        let current = Dictionary(processes.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        for p in orphan.tree.reversed() where p.uid == me && canQuit(p) {
            if p.pid == orphan.root.pid || current[p.pid] == p.path { _ = sampler.kill(p.pid, force: false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Monitor.shared.lastOrphanScan = .distantPast; Monitor.shared.tick() }
    }

    /// SIGKILL to each pid at once; then sample soon so the list shows the result.
    func forceQuit(_ procs: [Proc]) {
        for p in procs where canQuit(p) { _ = sampler.kill(p.pid, force: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Monitor.shared.tick() }
    }

    private func loadDemo() {
        let d = Demo.state()
        processes = d.processes
        args = d.args
        cpu = d.cpu
        memory = d.memory
        fans = d.fans
        temps = d.temps
        alerts = d.alerts
        orphans = OrphanDetector.find(d.processes, me: Demo.me, launchdPIDs: [], regularApps: [3120, 3501, 3602, 3710, 2210, 1201]) { d.args[$0] }
        if let history { Demo.seed(history, procs: d.processes) }
        FanControl.shared.loadDemo()
    }

    func dismiss(_ id: String) {
        dismissed.insert(id)
        orphans.removeAll { "orphan:\($0.root.pid)" == id }
        alerts.removeAll { "alert:\($0.key)" == id }
    }

    private func notify(id: String, title: String, body: String) {
        guard !notified.contains(id) else { return }
        notified.insert(id)
        // Run as a bare binary (swift run, --snapshot) there is no bundle, and asking for
        // the notification centre raises an exception.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            c.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    // Derived for the views.
    var machineCores: Double { cpu / 100 * Double(cores) }

    func explanation(_ p: Proc) -> Explanation? { Explain.note(for: p, args: args[p.pid]) }

    func baseline(_ p: Proc) -> History.Baseline? { history?.baseline(p.key) }

    func isOrphaned(_ pid: Int32) -> Orphan? { orphans.first { o in o.tree.contains { $0.pid == pid } } }
}

/// The SMC and its sensor list, touched only from the sampling queue. Finding the
/// temperature sensors walks every SMC key once, so it waits for the first read.
final class Sensors: @unchecked Sendable {
    private let smc = SMC()
    private lazy var temps: Temperatures? = smc.map(Temperatures.init)

    func read() -> (fans: [Fan]?, temps: (cpu: Double?, gpu: Double?)?, held: Bool?) {
        guard let smc else { return (nil, nil, nil) }
        return (Fans.read(smc), temps?.read(), Fans.held(smc))
    }
}
