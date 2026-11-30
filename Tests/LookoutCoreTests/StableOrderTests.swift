import XCTest
@testable import LookoutCore

final class StableOrderTests: XCTestCase {
    func testNearTiesDoNotSwap() {
        var o = StableOrder<Int32>()
        o.update(values: [1: 4.3, 2: 4.1, 3: 1], limit: 10, frozen: false)
        XCTAssertEqual(o.ids, [1, 2, 3])
        o.update(values: [1: 4.1, 2: 4.4, 3: 1], limit: 10, frozen: false)   // 4.4 is not clearly above 4.1
        XCTAssertEqual(o.ids, [1, 2, 3])
        o.update(values: [1: 4.1, 2: 9, 3: 1], limit: 10, frozen: false)     // clear lead moves up
        XCTAssertEqual(o.ids, [2, 1, 3])
    }

    func testClearLeaderClimbsSeveralPlaces() {
        var o = StableOrder<Int32>()
        o.update(values: [1: 30, 2: 20, 3: 10, 4: 1], limit: 10, frozen: false)
        o.update(values: [1: 30, 2: 20, 3: 10, 4: 90], limit: 10, frozen: false)
        XCTAssertEqual(o.ids, [4, 1, 2, 3])
    }

    func testFrozenKeepsEverythingIncludingEndedRows() {
        var o = StableOrder<Int32>()
        o.update(values: [1: 50, 2: 20, 3: 10], limit: 10, frozen: false)
        o.update(values: [2: 80, 3: 10, 9: 99], limit: 10, frozen: true)     // 1 ended, 9 is new
        XCTAssertEqual(o.ids, [1, 2, 3])
        o.update(values: [2: 80, 3: 10, 9: 99], limit: 10, frozen: false)    // thawed: catch up
        XCTAssertEqual(o.ids, [2, 9, 3], "99 vs 80 is within the margin: the newcomer stays below")
    }

    func testLimitAndNewcomers() {
        var o = StableOrder<Int32>()
        o.update(values: [1: 5, 2: 4, 3: 3], limit: 2, frozen: false)
        XCTAssertEqual(o.ids, [1, 2])
        o.update(values: [1: 5, 2: 4, 3: 3, 4: 50], limit: 2, frozen: false)
        XCTAssertEqual(o.ids, [4, 1])
    }

    func testSmootherSettles() {
        var s = Smoother(tau: 6)
        _ = s.update([1: 0], dt: 2)
        let a = s.update([1: 100], dt: 2)[1]!
        XCTAssertGreaterThan(a, 20); XCTAssertLessThan(a, 35)
        var v = a
        for _ in 0..<20 { v = s.update([1: 100], dt: 2)[1]! }
        XCTAssertGreaterThan(v, 99)
        XCTAssertEqual(s.update([1: 7], dt: 600)[1]!, 7, accuracy: 0.01, "after a long gap it follows at once")
    }
}
