import Foundation

/// A ranked list that doesn't jitter. Plain sorting on every sample swaps rows whose values
/// differ by a hair; here a row only moves above its neighbour when it is clearly bigger
/// (`relative` times it plus `absolute`), new rows enter by the same rule, and while
/// `frozen` nothing moves, joins or leaves at all.
public struct StableOrder<ID: Hashable & Comparable & Sendable>: Equatable, Sendable {
    public private(set) var ids: [ID] = []
    public let relative: Double
    public let absolute: Double

    public init(relative: Double = 1.25, absolute: Double = 0.5) {
        self.relative = relative
        self.absolute = absolute
    }

    /// `a` has clearly overtaken `b`.
    func beats(_ a: Double, _ b: Double) -> Bool { a > b * relative + absolute }

    public mutating func update(values: [ID: Double], limit: Int, frozen: Bool) {
        if frozen { return }
        var list = ids.filter { values[$0] != nil }
        let shown = Set(list)
        // Newcomers: the biggest not already shown, best first, so they bubble up in order.
        let newcomers = values.filter { !shown.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
        list += newcomers
        // Insertion sort that only swaps on a clear lead: stable for near-ties.
        if list.count > 1 {
            for i in 1..<list.count {
                var j = i
                while j > 0, beats(values[list[j]]!, values[list[j - 1]]!) {
                    list.swapAt(j, j - 1)
                    j -= 1
                }
            }
        }
        ids = Array(list.prefix(limit))
    }

    public mutating func reset() { ids = [] }
}

/// Exponential moving average per process: steadier numbers for ranking and display.
public struct Smoother: Sendable {
    public var tau: Double
    private var values: [Int32: Double] = [:]

    public init(tau: Double = 6) { self.tau = tau }

    public mutating func update(_ raw: [Int32: Double], dt: Double) -> [Int32: Double] {
        let alpha = 1 - exp(-dt / max(tau, 0.1))
        var next: [Int32: Double] = [:]
        next.reserveCapacity(raw.count)
        for (pid, v) in raw {
            if let old = values[pid] { next[pid] = old + alpha * (v - old) } else { next[pid] = v }
        }
        values = next
        return next
    }
}
