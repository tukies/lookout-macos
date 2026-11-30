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
}
