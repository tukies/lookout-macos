import Foundation

/// One fan as the SMC reports it.
public struct Fan: Equatable, Sendable, Identifiable, Codable {
    public let index: Int
    public var rpm: Double
    public var min: Double
    public var max: Double
    public var target: Double?
    /// True when something (this app) set it to a fixed speed; false means macOS controls it.
    public var manual: Bool
    public var id: Int { index }

    public init(index: Int, rpm: Double, min: Double, max: Double, target: Double?, manual: Bool) {
        self.index = index; self.rpm = rpm; self.min = min; self.max = max; self.target = target; self.manual = manual
    }

    /// 0 to 1 between the fan's own minimum and maximum.
    public var level: Double { max > min ? Swift.max(0, Swift.min(1, (rpm - min) / (max - min))) : 0 }
}

/// The three SMC calls fan control needs, so tests can stand in for the hardware.
public protocol SMCAccess {
    func double(_ key: String) -> Double?
    func exists(_ key: String) -> Bool
    func write(_ key: String, _ value: Double) throws
}

extension SMC: SMCAccess {}

/// Reads fans (no privileges) and, as root, sets them. The keys are the same on Intel and
/// Apple silicon: FNum, F<i>Ac (actual), F<i>Mn, F<i>Mx, F<i>Tg (target), F<i>Md (mode).
/// Apple silicon from the M3 on also has `Ftst`, which must be 1 before macOS's own
/// thermal control lets go of the fans, and 0 to hand them back.
///
/// The SMC takes a write before it shows it: for up to half a second a read still returns
/// the old value. Nothing here may decide on a key it has just written without waiting.
public enum Fans {
    /// What `lookout-fanctl version` prints. The helper is installed once and app updates
    /// don't replace it, so raise this whenever the helper's behaviour changes: Lookout then
    /// offers to update it. (Helpers up to 0.7.0 don't know the command.)
    public static let helperVersion = 2

    public static func count(_ smc: some SMCAccess) -> Int { Int(smc.double("FNum") ?? 0) }

    public static func read(_ smc: some SMCAccess) -> [Fan] {
        (0..<count(smc)).compactMap { i in
            guard let rpm = smc.double("F\(i)Ac") else { return nil }
            let mode = smc.double("F\(i)Md") ?? 0
            return Fan(index: i, rpm: Swift.max(0, rpm), min: smc.double("F\(i)Mn") ?? 0, max: smc.double("F\(i)Mx") ?? 0,
                       target: smc.double("F\(i)Tg"), manual: mode == 1)
        }
    }

    private static func isManual(_ smc: some SMCAccess, _ i: Int) -> Bool { smc.double("F\(i)Md") == 1 }

    /// True while macOS can't control the fans: one is fixed, or its thermal control is
    /// still locked out. Fans that all read "auto" are not enough: with the lock on they
    /// stay near their minimum however hot the Mac gets. Needs no privileges.
    public static func held(_ smc: some SMCAccess) -> Bool {
        smc.double("Ftst") == 1 || (0..<count(smc)).contains { isManual(smc, $0) }
    }

    public enum ControlError: Error, CustomStringConvertible {
        case noFan(Int), outOfRange(Double, Double, Double), notReleased, notHandedBack
        public var description: String {
            switch self {
            case .noFan(let i): return "No fan \(i)"
            case .outOfRange(let v, let lo, let hi): return "\(Int(v)) rpm is outside \(Int(lo))–\(Int(hi))"
            case .notReleased: return "macOS did not hand over fan control"
            case .notHandedBack: return "The fans did not go back to macOS"
            }
        }
    }

    /// Fixes fan `i` at `rpm`, which must lie within the fan's own minimum and maximum. Root only.
    public static func setManual(_ smc: some SMCAccess, fan i: Int, rpm: Double, wait: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        let fans = read(smc)
        guard let f = fans.first(where: { $0.index == i }) else { throw ControlError.noFan(i) }
        guard rpm >= f.min, rpm <= f.max else { throw ControlError.outOfRange(rpm, f.min, f.max) }
        do {
            if smc.exists("Ftst") { try smc.write("Ftst", 1) }
            // After Ftst, thermalmonitord can take a few seconds to let go; the mode write fails until it does.
            var lastError: Error?
            for _ in 0..<20 {
                do {
                    try smc.write("F\(i)Md", 1)
                    lastError = nil
                    if smc.double("F\(i)Md") == 1 { break }
                } catch { lastError = error }
                wait(0.5)
            }
            if let lastError { throw lastError }
            guard smc.double("F\(i)Md") == 1 else { throw ControlError.notReleased }
            try smc.write("F\(i)Tg", rpm)
        } catch {
            // Never leave macOS's thermal control switched off (Ftst) or a fan in manual
            // mode without a target: hand this fan back before reporting the failure.
            try? setAuto(smc, fan: i, wait: wait)
            throw error
        }
    }

    /// Gives fan `i` (or every fan) back to macOS, and returns only once the SMC shows it.
    /// Root only.
    public static func setAuto(_ smc: some SMCAccess, fan i: Int?, wait: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        let all = 0..<count(smc)
        let asked = all.filter { i == nil || $0 == i }
        // Try every fan even if one write fails: one stuck fan must not keep the rest fixed.
        var modeError: Error?
        settle(wait) { first in
            modeError = nil
            for n in asked where first || isManual(smc, n) {
                do { try smc.write("F\(n)Md", 0) } catch { modeError = modeError ?? error }
            }
            return modeError == nil && !asked.contains { isManual(smc, $0) }
        }
        var lockError: Error?
        // One fan handed back: the lock stays while another is still fixed. All of them: it
        // goes whatever the modes say, because macOS must be able to cool the Mac.
        if smc.exists("Ftst"), i == nil || !all.contains(where: { isManual(smc, $0) }) {
            let free = settle(wait) { _ in
                lockError = nil
                do { try smc.write("Ftst", 0) } catch { lockError = error }
                return lockError == nil && smc.double("Ftst") != 1
            }
            if !free { lockError = lockError ?? ControlError.notHandedBack }
        }
        if let error = modeError ?? lockError { throw error }
        if asked.contains(where: { isManual(smc, $0) }) { throw ControlError.notHandedBack }
    }

    /// Repeats `step` until it returns true, for up to two seconds.
    @discardableResult
    private static func settle(_ wait: (Double) -> Void, _ step: (_ first: Bool) -> Bool) -> Bool {
        for n in 0..<20 {
            if step(n == 0) { return true }
            wait(0.1)
        }
        return false
    }

    /// The app's side of handing every fan back: runs the helper, then checks the result
    /// itself, and runs it again if macOS is still shut out. An installed helper may be an
    /// older one that reports success too early; running it a second time does release.
    /// - Parameters:
    ///   - run: one `auto all` run of the helper; nil on success, else what went wrong.
    ///   - held: reads whether macOS is still shut out.
    /// - Returns: nil once macOS has the fans, else what went wrong.
    public static func release(attempts: Int = 3, run: () -> String?, held: () -> Bool,
                               wait: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> String? {
        var failure: String?
        for _ in 0..<attempts {
            failure = run()
            for _ in 0..<8 {
                if !held() { return nil }
                wait(0.15)
            }
        }
        return failure ?? ControlError.notHandedBack.description
    }
}

/// What was last asked of the fans, and whether they still have to be handed back. Runs of
/// the helper take seconds and queue up, so a result can arrive after a newer request: only
/// the newest one's result may change what the panel says.
public struct FanRequests: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case auto, fixed(Double) }

    public private(set) var mode: Mode = .auto
    public private(set) var error: String?
    /// Lookout fixed the fans, or tried to, and has not seen them back with macOS since.
    public private(set) var needsRelease = false
    private var latest = 0

    public init(mode: Mode = .auto) { self.mode = mode }

    /// Notes a request; pass the number it returns to `finish`.
    public mutating func begin(_ newMode: Mode) -> Int {
        latest += 1
        mode = newMode
        error = nil
        if newMode != .auto { needsRelease = true }
        return latest
    }

    /// - Parameters:
    ///   - failure: what went wrong, or nil.
    ///   - released: macOS was seen to have the fans when the run ended.
    public mutating func finish(_ id: Int, failure: String?, released: Bool) {
        guard id == latest else { return }
        error = failure
        // A failed run never leaves fans fixed on purpose: it hands them back.
        if failure != nil { mode = .auto }
        if mode == .auto { needsRelease = !released }
    }
}

/// Hottest CPU and GPU sensor, in °C. Apple silicon names its core sensors Tp…/Te… (CPU)
/// and Tg… (GPU); Intel Macs use TC… and TG…, where Tp… is the power supply. The list is
/// found once, then only those keys are read.
public final class Temperatures: @unchecked Sendable {
    private let smc: SMC
    private let cpuKeys: [String], gpuKeys: [String]

    public init(smc: SMC) {
        self.smc = smc
        #if arch(arm64)
        (cpuKeys, gpuKeys) = Self.sensors(in: smc.allKeys(), appleSilicon: true)
        #else
        (cpuKeys, gpuKeys) = Self.sensors(in: smc.allKeys(), appleSilicon: false)
        #endif
    }

    /// Chosen by architecture, not by which keys exist: Apple silicon also has TC… keys.
    static func sensors(in keys: [String], appleSilicon: Bool) -> (cpu: [String], gpu: [String]) {
        appleSilicon
            ? (keys.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }, keys.filter { $0.hasPrefix("Tg") })
            : (keys.filter { $0.hasPrefix("TC") }, keys.filter { $0.hasPrefix("TG") })
    }

    public var available: Bool { !cpuKeys.isEmpty }

    public func read() -> (cpu: Double?, gpu: Double?) {
        func hottest(_ k: [String]) -> Double? { k.compactMap { smc.double($0) }.filter { $0 > 1 && $0 < 150 }.max() }
        return (hottest(cpuKeys), hottest(gpuKeys))
    }
}
