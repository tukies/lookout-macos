import XCTest
@testable import LookoutCore

final class CoreTests: XCTestCase {
    func proc(_ pid: Int32, ppid: Int32 = 1, name: String, path: String, cpu: Double = 0, uid: uid_t = getuid()) -> Proc {
        .init(pid: pid, ppid: ppid, uid: uid, name: name, path: path, started: Date(), cpu: cpu, memory: 10 << 20, direct: true)
    }

    func testSamplerSeesThisProcessAndMeasuresCPU() {
        let s = ProcessSampler()
        _ = s.sample(psEvery: 60)
        let end = Date().addingTimeInterval(0.3)
        var x = 0.0; while Date() < end { x += sin(x) }   // burn CPU
        let procs = s.sample(psEvery: 60)
        let me = procs.first { $0.pid == getpid() }
        XCTAssertNotNil(me)
        XCTAssertTrue(me!.direct)
        XCTAssertGreaterThan(me!.cpu, 30, "busy loop should show well over 30% of a core")
        XCTAssertGreaterThan(me!.memory, 1 << 20)
        XCTAssertGreaterThan(procs.count, 50)
        XCTAssertTrue(procs.contains { !$0.direct }, "root processes come from ps")
    }

    func testLoginWindowIsSessionCritical() {
        XCTAssertTrue(proc(433, name: "loginwindow", path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow").isSessionCritical)
        XCTAssertFalse(proc(500, name: "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder").isSessionCritical)
        XCTAssertFalse(proc(501, name: "zsh", path: "/bin/zsh").isSessionCritical)
    }

    func testArgumentsOfOwnProcess() {
        XCTAssertEqual(ProcessSampler.arguments(getpid())?.isEmpty, false)
    }

    func testPSTimeParsing() {
        XCTAssertEqual(ProcessSampler.cpuSeconds("0:01.50"), 1.5)
        XCTAssertEqual(ProcessSampler.cpuSeconds("1:01:01.00"), 3661)
        XCTAssertEqual(ProcessSampler.cpuSeconds("2-00:00:01"), 172_801)
        XCTAssertNil(ProcessSampler.cpuSeconds("x"))
    }

    func testBaselinePercentiles() {
        let b = History.baseline(sorted: (1...100).map(Double.init))!
        XCTAssertEqual(b.minutes, 100); XCTAssertEqual(b.median, 50); XCTAssertEqual(b.p95, 95)
    }

    func testHistoryRoundTripAndBaseline() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let h = try History(url: url)
        let p = proc(10, name: "node", path: "/usr/local/bin/node", cpu: 40)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<5 { h.record([p], machineCPU: 10, memUsed: 1, fanRPM: 2000, temp: 50, dt: 60, at: t0.addingTimeInterval(Double(i) * 60)) }
        h.flush()
        let b = h.baseline("/usr/local/bin/node", now: t0.addingTimeInterval(600))
        XCTAssertEqual(b?.minutes, 5)
        XCTAssertEqual(b?.median ?? 0, 40, accuracy: 0.01)
        XCTAssertEqual(h.system(since: t0).count, 5)
    }

    func testSummaryKeepsShortPeaksThatAveragingHides() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = (0..<10_000).map { i in
            History.SystemRow(at: t0.addingTimeInterval(Double(i) * 60), cpu: i == 5000 ? 900 : 100, memUsed: 1, fanRPM: nil, temp: i == 5000 ? 116 : 60)
        }
        let s = HistorySummary(rows)
        XCTAssertLessThanOrEqual(s.points.count, 240)
        XCTAssertLessThan(s.points.compactMap(\.temp).max()!, 70)
        XCTAssertEqual(s.peakTemp, 116)
        XCTAssertEqual(s.peakCPU, 900)
        XCTAssertEqual(s.averageCPU, 100.08, accuracy: 0.001)
        XCTAssertEqual(HistorySummary([]).points, [])
        XCTAssertNil(HistorySummary([]).peakTemp)
    }

    /// A long read for the History tab must not hold up recording or baselines.
    func testReadingDoesNotBlockRecording() throws {
        let h = try History(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite"))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let procs = (0..<200).map { proc(Int32($0 + 10), name: "p\($0)", path: "/bin/p\($0)", cpu: 5) }
        DispatchQueue.concurrentPerform(iterations: 2) { worker in
            for i in 0..<60 {
                if worker == 0 { h.record(procs, machineCPU: 10, memUsed: 1, fanRPM: nil, temp: 50, dt: 60, at: t0.addingTimeInterval(Double(i) * 60)) }
                else { _ = h.top(since: t0); _ = h.system(since: t0) }
            }
        }
        h.flush()
        XCTAssertEqual(h.system(since: t0).count, 60, "no minute lost while reading")
        XCTAssertEqual(h.top(since: t0, limit: 500).count, 200)
    }

    func testWatchdogFlagsAboveUsualOnlyAfterThreeMinutes() {
        var w = Watchdog()
        let base = History.Baseline(minutes: 1000, median: 2, p95: 5)   // threshold max(20, 17.5) = 20
        let p = proc(5, name: "node", path: "/n", cpu: 60)
        var alerts: [Watchdog.Alert]? = nil
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for s in 0..<(4 * 6) {   // 4 minutes of 10 s samples
            if let a = w.feed([p], dt: 10, at: t0.addingTimeInterval(Double(s) * 10), baseline: { _ in base }) { alerts = a }
        }
        XCTAssertEqual(alerts?.first?.name, "node")
        // Below threshold: nothing.
        var quiet = Watchdog()
        var none: [Watchdog.Alert]? = nil
        let low = proc(5, name: "node", path: "/n", cpu: 12)
        for s in 0..<24 { if let a = quiet.feed([low], dt: 10, at: t0.addingTimeInterval(Double(s) * 10), baseline: { _ in base }) { none = a } }
        XCTAssertEqual(none, [])
    }

    func testOrphanHeadlessChromeTree() {
        let root = proc(100, name: "Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let gpu = proc(101, ppid: 100, name: "Google Chrome Helper (GPU)", path: "/Applications/Google Chrome.app/Contents/Frameworks/x/Helpers/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)", cpu: 400)
        let normal = proc(200, name: "Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        let found = OrphanDetector.find([root, gpu, normal], launchdPIDs: [], regularApps: [200]) { pid in
            pid == 100 ? ["chrome", "--headless=new", "--user-data-dir=/var/folders/ab/T/marblz-cap-123"] : nil
        }
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].kind, .automationBrowser)
        XCTAssertEqual(found[0].tree.count, 2)
        XCTAssertEqual(found[0].cpu, 400)
        XCTAssertEqual(found[0].origin, "temporary folder marblz-cap-123")
    }

    func testOrphanIgnoresLaunchdJobsAndShellChildren() {
        let agent = proc(300, name: "node", path: "/opt/homebrew/bin/node")
        let devServer = proc(301, ppid: 999, name: "node", path: "/opt/homebrew/bin/node")
        let leftover = proc(302, name: "node", path: "/opt/homebrew/bin/node")
        let found = OrphanDetector.find([agent, devServer, leftover], launchdPIDs: [300], regularApps: []) { _ in ["node", "/Users/x/proj/server.js"] }
        XCTAssertEqual(found.map(\.root.pid), [302])
    }

    func testOrphanSkipsServicesThatDetachOnPurpose() {
        let watchman = proc(400, name: "watchman", path: "/opt/homebrew/bin/watchman")
        let gradle = proc(401, name: "java", path: "/usr/bin/java")
        let pm2 = proc(402, name: "node", path: "/opt/homebrew/bin/node")
        let args: [Int32: [String]] = [400: ["watchman", "--foreground"],
                                       401: ["java", "-cp", "gradle-launcher.jar", "org.gradle.launcher.daemon.bootstrap.GradleDaemon"],
                                       402: ["PM2 v5.3.0: God Daemon (/Users/x/.pm2)"]]
        XCTAssertEqual(OrphanDetector.find([watchman, gradle, pm2], launchdPIDs: [], regularApps: []) { args[$0] }, [])
    }

    func testSMCDecode() {
        XCTAssertEqual(SMC.decode(type: "flt ", bytes: [0x00, 0xd0, 0x10, 0x45]), .float(2317))
        XCTAssertEqual(SMC.decode(type: "ui8 ", bytes: [3]), .uint(3))
        XCTAssertEqual(SMC.decode(type: "fpe2", bytes: [0x17, 0x70]), .float(1500))
        XCTAssertEqual(SMC.decode(type: "sp78", bytes: [0x3a, 0x80]), .float(58.5))
        XCTAssertEqual(SMC.decode(type: "sp78", bytes: [0xff, 0x00]), .float(-1))
    }

    func testTemperatureSensorsByArchitecture() {
        let keys = ["Tp01", "Te05", "Tg0f", "TC0P", "TC0D", "TG0P", "Tp0P", "TB0T"]
        let arm = Temperatures.sensors(in: keys, appleSilicon: true)
        XCTAssertEqual(arm.cpu, ["Tp01", "Te05", "Tp0P"])
        XCTAssertEqual(arm.gpu, ["Tg0f"])
        let intel = Temperatures.sensors(in: keys, appleSilicon: false)
        XCTAssertEqual(intel.cpu, ["TC0P", "TC0D"])
        XCTAssertEqual(intel.gpu, ["TG0P"])
    }

    func testMemoryAndFansRead() {
        let m = MemoryStats.read()
        XCTAssertGreaterThan(m.total, 1 << 30)
        XCTAssertGreaterThan(m.used, 0)
        XCTAssertLessThanOrEqual(m.used, m.total)
        if let smc = SMC() { XCTAssertEqual(Fans.read(smc).count, Fans.count(smc)) }
    }

    func testExplain() {
        XCTAssertEqual(Explain.note(for: proc(1, name: "mds_stores", path: "/x"))?.verdict, .wait)
        let gpu = proc(2, name: "Google Chrome Helper (GPU)", path: "/Applications/Google Chrome.app/Contents/x")
        XCTAssertTrue(Explain.note(for: gpu, args: ["--type=gpu-process", "--use-angle=swiftshader", "--headless=new"])!.what.contains("SwiftShader"))
    }
}
