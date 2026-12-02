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

/// Reads fans (no privileges) and, as root, sets them. The keys are the same on Intel and
/// Apple silicon: FNum, F<i>Ac (actual), F<i>Mn, F<i>Mx, F<i>Tg (target), F<i>Md (mode).
/// Apple silicon from the M3 on also has `Ftst`, which must be 1 before macOS's own
/// thermal control lets go of the fans, and 0 to hand them back.
public enum Fans {
    public static func count(_ smc: SMC) -> Int { Int(smc.double("FNum") ?? 0) }

    public static func read(_ smc: SMC) -> [Fan] {
        (0..<count(smc)).compactMap { i in
            guard let rpm = smc.double("F\(i)Ac") else { return nil }
            let mode = smc.double("F\(i)Md") ?? 0
            return Fan(index: i, rpm: Swift.max(0, rpm), min: smc.double("F\(i)Mn") ?? 0, max: smc.double("F\(i)Mx") ?? 0,
                       target: smc.double("F\(i)Tg"), manual: mode == 1)
        }
    }

    public enum ControlError: Error, CustomStringConvertible {
        case noFan(Int), outOfRange(Double, Double, Double), notReleased
        public var description: String {
            switch self {
            case .noFan(let i): return "No fan \(i)"
            case .outOfRange(let v, let lo, let hi): return "\(Int(v)) rpm is outside \(Int(lo))–\(Int(hi))"
            case .notReleased: return "macOS did not hand over fan control"
            }
        }
    }

    /// Fixes fan `i` at `rpm`, which must lie within the fan's own minimum and maximum. Root only.
    public static func setManual(_ smc: SMC, fan i: Int, rpm: Double, wait: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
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
            try? setAuto(smc, fan: i)
            throw error
        }
    }

    /// Gives fan `i` (or every fan) back to macOS. Root only.
    public static func setAuto(_ smc: SMC, fan i: Int?) throws {
        let all = (0..<count(smc))
        // Try every fan even if one write fails: one stuck fan must not keep the rest fixed.
        var firstError: Error?
        for n in all where i == nil || n == i {
            do { try smc.write("F\(n)Md", 0) } catch { firstError = firstError ?? error }
        }
        // Hand the thermal system back only once no fan is still fixed.
        if smc.exists("Ftst"), all.allSatisfy({ smc.double("F\($0)Md") != 1 }) {
            do { try smc.write("Ftst", 0) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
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
