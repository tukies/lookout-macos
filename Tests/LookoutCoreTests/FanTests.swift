import XCTest
@testable import LookoutCore

/// An SMC that, like the real one, keeps returning the old value for a while after a write.
/// Time passes only through `wait`.
private final class FakeSMC: SMCAccess {
    struct Refused: Error {}
    var values: [String: Double]
    var lag: Double
    var refused: Set<String> = []
    var now = 0.0
    private var inFlight: [(key: String, value: Double, at: Double)] = []

    init(fans: Int = 2, manual: Bool = false, lock: Double? = 0, lag: Double = 0.5) {
        values = ["FNum": Double(fans)]
        for i in 0..<fans {
            values["F\(i)Ac"] = 3000; values["F\(i)Mn"] = 2317; values["F\(i)Mx"] = 6800
            values["F\(i)Tg"] = 3000; values["F\(i)Md"] = manual ? 1 : 0
        }
        if let lock { values["Ftst"] = lock }
        self.lag = lag
    }

    func wait(_ s: Double) {
        now += s
        for w in inFlight where w.at <= now + 1e-9 { values[w.key] = w.value }
        inFlight.removeAll { $0.at <= now + 1e-9 }
    }
    func double(_ key: String) -> Double? { values[key] }
    func exists(_ key: String) -> Bool { values[key] != nil }
    func write(_ key: String, _ value: Double) throws {
        guard values[key] != nil, !refused.contains(key) else { throw Refused() }
        if lag == 0 { values[key] = value } else { inFlight.append((key, value, now + lag)) }
    }
}

final class FanTests: XCTestCase {
    /// The bug in 0.7.0: the mode still read "fixed" right after it was cleared, so the
    /// thermal lock was left on while everything reported Auto.
    func testAutoLiftsTheLockAlthoughReadsLagBehindWrites() throws {
        let smc = FakeSMC(manual: true, lock: 1)
        XCTAssertTrue(Fans.held(smc))
        try Fans.setAuto(smc, fan: nil, wait: smc.wait)
        XCTAssertEqual(smc.values["Ftst"], 0)
        XCTAssertEqual(smc.values["F0Md"], 0)
        XCTAssertEqual(smc.values["F1Md"], 0)
        XCTAssertFalse(Fans.held(smc))
    }

    func testLockWithEveryFanOnAutoCountsAsHeld() throws {
        let smc = FakeSMC(manual: false, lock: 1)
        XCTAssertTrue(Fans.held(smc))
        try Fans.setAuto(smc, fan: nil, wait: smc.wait)
        XCTAssertFalse(Fans.held(smc))
    }

    func testOneFanBackKeepsTheLockForTheOther() throws {
        let smc = FakeSMC(manual: true, lock: 1)
        try Fans.setAuto(smc, fan: 0, wait: smc.wait)
        XCTAssertEqual(smc.values["F0Md"], 0)
        XCTAssertEqual(smc.values["F1Md"], 1)
        XCTAssertEqual(smc.values["Ftst"], 1)
        try Fans.setAuto(smc, fan: 1, wait: smc.wait)
        XCTAssertEqual(smc.values["Ftst"], 0)
    }

    func testAStuckFanIsReportedButTheOthersAndTheLockAreReleased() {
        let smc = FakeSMC(manual: true, lock: 1)
        smc.refused = ["F0Md"]
        XCTAssertThrowsError(try Fans.setAuto(smc, fan: nil, wait: smc.wait))
        XCTAssertEqual(smc.values["F1Md"], 0)
        XCTAssertEqual(smc.values["Ftst"], 0)
    }

    func testALockThatWillNotLiftIsAnError() {
        let smc = FakeSMC(manual: true, lock: 1, lag: 60)
        XCTAssertThrowsError(try Fans.setAuto(smc, fan: nil, wait: smc.wait))
        XCTAssertLessThan(smc.now, 5, "gives up rather than hanging")
    }

    func testMacsWithoutTheLock() throws {
        let smc = FakeSMC(manual: true, lock: nil)
        try Fans.setAuto(smc, fan: nil, wait: smc.wait)
        XCTAssertFalse(Fans.held(smc))
        XCTAssertNil(smc.values["Ftst"])
    }

    func testFixThenRelease() throws {
        let smc = FakeSMC()
        for i in 0..<2 { try Fans.setManual(smc, fan: i, rpm: 5000, wait: smc.wait) }
        smc.wait(1)
        XCTAssertEqual(smc.values["F1Tg"], 5000)
        XCTAssertTrue(Fans.held(smc))
        XCTAssertThrowsError(try Fans.setManual(smc, fan: 0, rpm: 9000, wait: smc.wait))
        try Fans.setAuto(smc, fan: nil, wait: smc.wait)
        XCTAssertFalse(Fans.held(smc))
    }

    func testAFailedFixLeavesTheFansWithMacOS() {
        let smc = FakeSMC()
        smc.refused = ["F0Tg"]
        XCTAssertThrowsError(try Fans.setManual(smc, fan: 0, rpm: 5000, wait: smc.wait))
        XCTAssertFalse(Fans.held(smc))
    }

    // MARK: The app's check on the helper

    /// `auto all` as the 0.7.0 helper does it: no waiting, success either way.
    private func oldHelper(_ smc: FakeSMC) -> String? {
        for i in 0..<2 { try? smc.write("F\(i)Md", 0) }
        if smc.double("F0Md") != 1, smc.double("F1Md") != 1 { try? smc.write("Ftst", 0) }
        return nil
    }

    func testAnOldHelperIsRunAgainUntilTheLockIsOff() {
        let smc = FakeSMC(manual: true, lock: 1)
        var runs = 0
        XCTAssertNil(Fans.release(run: { runs += 1; return self.oldHelper(smc) }, held: { Fans.held(smc) }, wait: smc.wait))
        XCTAssertEqual(runs, 2)
        XCTAssertFalse(Fans.held(smc))
    }

    func testReleaseReportsFailure() {
        XCTAssertEqual(Fans.release(run: { "sudo: a password is required" }, held: { true }, wait: { _ in }), "sudo: a password is required")
        XCTAssertNotNil(Fans.release(run: { nil }, held: { true }, wait: { _ in }), "a helper that claims success is not believed")
    }

    // MARK: Requests

    /// Fixed fails while a newer Fixed is queued: that one still applies, so the panel must
    /// go on saying Fixed, and quitting must hand the fans back.
    func testAnOlderFailureDoesNotHideANewerFixedSpeed() {
        var r = FanRequests()
        let first = r.begin(.fixed(3000)), second = r.begin(.fixed(6000))
        r.finish(first, failure: "refused", released: true)
        XCTAssertEqual(r.mode, .fixed(6000))
        XCTAssertTrue(r.needsRelease)
        XCTAssertNil(r.error)
        r.finish(second, failure: nil, released: false)
        XCTAssertEqual(r.mode, .fixed(6000))
        XCTAssertTrue(r.needsRelease)
    }

    func testAFailedFixFallsBackToAuto() {
        var r = FanRequests()
        r.finish(r.begin(.fixed(3000)), failure: "refused", released: true)
        XCTAssertEqual(r.mode, .auto)
        XCTAssertEqual(r.error, "refused")
        XCTAssertFalse(r.needsRelease)
    }

    func testAutoThatDidNotReleaseStillNeedsRelease() {
        var r = FanRequests()
        r.finish(r.begin(.fixed(3000)), failure: nil, released: false)
        r.finish(r.begin(.auto), failure: "not handed back", released: false)
        XCTAssertEqual(r.mode, .auto)
        XCTAssertTrue(r.needsRelease)
        r.finish(r.begin(.auto), failure: nil, released: true)
        XCTAssertFalse(r.needsRelease)
    }
}
