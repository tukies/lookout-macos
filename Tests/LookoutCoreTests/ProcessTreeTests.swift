import XCTest
@testable import LookoutCore

final class ProcessTreeTests: XCTestCase {
    func p(_ pid: Int32, _ ppid: Int32, cpu: Double, mem: UInt64 = 1) -> Proc {
        Proc(pid: pid, ppid: ppid, uid: 501, name: "p\(pid)", path: "/p\(pid)", started: nil, cpu: cpu, memory: mem, direct: true)
    }

    func testTotalsAndRoots() {
        // launchd(1) → ghostty(10) → zsh(11) → claude(12) → node(13), node(14); finder(20)
        let f = ProcessForest([p(1, 0, cpu: 1), p(10, 1, cpu: 5), p(11, 10, cpu: 0), p(12, 11, cpu: 20),
                               p(13, 12, cpu: 30), p(14, 12, cpu: 1), p(20, 1, cpu: 2)])
        XCTAssertEqual(Set(f.roots), [1, 10, 20], "launchd's children are top level, not nested under it")
        XCTAssertEqual(f[10]?.cpu, 56)
        XCTAssertEqual(f[10]?.count, 5)
        XCTAssertEqual(f[12]?.children.sorted(), [13, 14])
        XCTAssertEqual(f[1]?.count, 1)
    }

    func testMissingParentAndCycleBecomeRoots() {
        let f = ProcessForest([p(5, 999, cpu: 1), p(6, 7, cpu: 1), p(7, 6, cpu: 1)])
        XCTAssertTrue(f.roots.contains(5))
        XCTAssertEqual(f.nodes.count, 3)
        XCTAssertTrue(f.roots.contains(6) || f.roots.contains(7), "a cycle still shows up")
    }

    func testParentCycleIsCutSoTheTreeEnds() {
        func proc(_ pid: Int32, _ ppid: Int32) -> Proc {
            .init(pid: pid, ppid: ppid, uid: 501, name: "p\(pid)", path: "/p\(pid)", started: nil, cpu: 1, memory: 1, direct: true)
        }
        // 10 and 11 name each other as parent (a reused pid caught mid-sample).
        let f = ProcessForest([proc(10, 11), proc(11, 10), proc(12, 11)])
        var seen: [Int32] = []
        func walk(_ pid: Int32) { seen.append(pid); for c in f[pid]?.children ?? [] { walk(c) } }
        for r in f.roots { walk(r) }
        XCTAssertEqual(seen.sorted(), [10, 11, 12], "every process once, and the walk ends")
        XCTAssertEqual(f.roots.reduce(0) { $0 + (f[$1]?.count ?? 0) }, 3)
    }

    func testFlushMidMinuteKeepsTheWholeMinute() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let h = try History(url: url)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func p(_ cpu: Double) -> Proc { .init(pid: 10, ppid: 1, uid: 501, name: "node", path: "/n", started: nil, cpu: cpu, memory: 1, direct: true) }
        h.record([p(100)], machineCPU: 100, memUsed: 1, fanRPM: nil, temp: nil, dt: 30, at: t0)
        h.flush()   // what opening the History tab does
        h.record([p(0)], machineCPU: 0, memUsed: 1, fanRPM: nil, temp: nil, dt: 30, at: t0.addingTimeInterval(30))
        h.flush()
        XCTAssertEqual(h.system(since: t0).first?.cpu ?? 0, 50, accuracy: 0.01)
        XCTAssertEqual(h.baseline("/n", now: t0.addingTimeInterval(120))?.median ?? 0, 50, accuracy: 0.01)
    }

    func testTopAveragesOverRecordedMinutesOnly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let h = try History(url: url)
        let p = Proc(pid: 10, ppid: 1, uid: 501, name: "node", path: "/n", started: nil, cpu: 80, memory: 1, direct: true)
        // Ten recorded minutes, the last of them an hour ago; asked about the last day.
        let t0 = Date().addingTimeInterval(-4200)
        for i in 0..<10 { h.record([p], machineCPU: 80, memUsed: 1, fanRPM: nil, temp: nil, dt: 60, at: t0.addingTimeInterval(Double(i) * 60)) }
        h.flush()
        let top = h.top(since: Date().addingTimeInterval(-86_400))
        XCTAssertEqual(top.first?.avgCPU ?? 0, 80, accuracy: 0.01)
        XCTAssertEqual(top.first?.minutes, 10)
    }
}
