import Darwin
import Foundation

/// Memory as Activity Monitor breaks it down, all in bytes.
public struct MemoryStats: Equatable, Sendable {
    public var total: UInt64
    /// Memory apps asked for (anonymous, not purgeable).
    public var app: UInt64
    /// Kernel memory that can't be paged out or compressed.
    public var wired: UInt64
    /// What the compressor holds, in physical bytes it occupies.
    public var compressed: UInt64
    /// File cache and purgeable memory: given back the moment something needs it.
    public var cached: UInt64
    public var free: UInt64
    public var swapUsed: UInt64
    public var swapTotal: UInt64
    public var pressure: Pressure

    public init(total: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64,
                swapUsed: UInt64, swapTotal: UInt64, pressure: Pressure) {
        self.total = total; self.app = app; self.wired = wired; self.compressed = compressed; self.cached = cached
        self.free = free; self.swapUsed = swapUsed; self.swapTotal = swapTotal; self.pressure = pressure
    }

    /// App + wired + compressed, as Activity Monitor's "Memory Used".
    public var used: UInt64 { app + wired + compressed }

    public enum Pressure: Int, Sendable, Comparable {
        case normal = 1, warning = 2, critical = 4
        public static func < (a: Pressure, b: Pressure) -> Bool { a.rawValue < b.rawValue }
        public var label: String { self == .normal ? "Normal" : self == .warning ? "Elevated" : "Critical" }
    }

    public static func read() -> MemoryStats {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        } == KERN_SUCCESS
        let page = UInt64(vm_kernel_page_size)
        let total = sysctlU64("hw.memsize") ?? 0
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        let level = Int(sysctlU64("kern.memorystatus_vm_pressure_level") ?? 1)
        guard ok else { return MemoryStats(total: total, app: 0, wired: 0, compressed: 0, cached: 0, free: 0, swapUsed: swap.xsu_used, swapTotal: swap.xsu_total, pressure: .normal) }
        let anon = UInt64(vm.internal_page_count), purgeable = UInt64(vm.purgeable_count)
        let app = (anon > purgeable ? anon - purgeable : 0) * page
        let wired = UInt64(vm.wire_count) * page
        let compressed = UInt64(vm.compressor_page_count) * page
        let cached = (UInt64(vm.external_page_count) + purgeable) * page
        let used = app + wired + compressed
        return MemoryStats(total: total, app: app, wired: wired, compressed: compressed, cached: cached,
                           free: total > used + cached ? total - used - cached : 0,
                           swapUsed: swap.xsu_used, swapTotal: swap.xsu_total,
                           pressure: Pressure(rawValue: level) ?? .normal)
    }
}

/// Whole-machine CPU from the kernel's tick counters: one call, no per-process work.
public final class CPUStats: @unchecked Sendable {
    private var last: host_cpu_load_info?
    public let cores = Int(sysctlU64("hw.logicalcpu") ?? 1)

    public init() { _ = read() }

    /// Busy share of the whole machine since the last call, 0 to 100.
    public func read() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        } == KERN_SUCCESS
        guard ok else { return 0 }
        defer { last = info }
        guard let l = last else { return 0 }
        func d(_ i: Int32) -> Double {
            let t = withUnsafeBytes(of: info.cpu_ticks) { $0.load(fromByteOffset: Int(i) * 4, as: UInt32.self) }
            let p = withUnsafeBytes(of: l.cpu_ticks) { $0.load(fromByteOffset: Int(i) * 4, as: UInt32.self) }
            return Double(t &- p)
        }
        let busy = d(CPU_STATE_USER) + d(CPU_STATE_SYSTEM) + d(CPU_STATE_NICE)
        let all = busy + d(CPU_STATE_IDLE)
        return all > 0 ? busy / all * 100 : 0
    }
}

func sysctlU64(_ name: String) -> UInt64? {
    var v: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    if sysctlbyname(name, &v, &size, nil, 0) == 0 {
        // Some keys are 32-bit.
        return size == 4 ? UInt64(UInt32(truncatingIfNeeded: v)) : v
    }
    return nil
}
