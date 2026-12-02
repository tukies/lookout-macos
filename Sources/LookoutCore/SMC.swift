import Foundation
import IOKit

/// The System Management Controller, through AppleSMC's user client. Reads need no
/// privileges; writes (fan control) need root, so only `lookout-fanctl` calls `write`.
///
/// Struct layout and selectors adapted from System Sentinel (MIT, Andrew Baker).
public final class SMC: @unchecked Sendable {
    struct KeyInfo { var dataSize: UInt32 = 0; var dataType: UInt32 = 0; var dataAttributes: UInt8 = 0 }
    /// SMCKeyData_t, laid out as the kernel expects: 80 bytes.
    struct Param {
        var key: UInt32 = 0
        var vers = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt16(0))
        var pLimit = (UInt16(0), UInt16(0), UInt32(0), UInt32(0), UInt32(0))
        var info = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes = (UInt64(0), UInt64(0), UInt64(0), UInt64(0))
    }

    private enum Selector: UInt8 { case read = 5, write = 6, index = 8, info = 9 }

    public enum Value: Equatable, Sendable {
        case float(Double)
        case uint(UInt64)
        case raw([UInt8])

        public var double: Double? {
            switch self {
            case .float(let d): return d
            case .uint(let u): return Double(u)
            case .raw: return nil
            }
        }
    }

    private var conn: io_connect_t = 0
    private let lock = NSLock()

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == kIOReturnSuccess else { return nil }
    }

    deinit { IOServiceClose(conn) }

    public static func fourcc(_ s: String) -> UInt32 { s.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }
    public static func name(_ k: UInt32) -> String {
        String(decoding: [24, 16, 8, 0].map { UInt8((k >> $0) & 0xff) }, as: UTF8.self)
    }

    private func call(_ p: inout Param) -> kern_return_t {
        var out = Param()
        var size = MemoryLayout<Param>.stride
        let r = IOConnectCallStructMethod(conn, 2, &p, MemoryLayout<Param>.stride, &out, &size)
        p = out
        if r != kIOReturnSuccess { return r }
        return out.result == 0 ? kIOReturnSuccess : kIOReturnError
    }

    func info(_ key: UInt32) -> KeyInfo? {
        var p = Param(); p.key = key; p.data8 = Selector.info.rawValue
        return call(&p) == kIOReturnSuccess ? p.info : nil
    }

    public func exists(_ key: String) -> Bool { lock.withLock { info(Self.fourcc(key)) != nil } }

    /// Raw bytes and type of a key.
    public func readRaw(_ key: String) -> (type: String, bytes: [UInt8])? {
        lock.lock(); defer { lock.unlock() }
        let k = Self.fourcc(key)
        guard let i = info(k) else { return nil }
        var p = Param(); p.key = k; p.info.dataSize = i.dataSize; p.data8 = Selector.read.rawValue
        guard call(&p) == kIOReturnSuccess else { return nil }
        let n = Int(min(i.dataSize, 32))
        let bytes = withUnsafeBytes(of: p.bytes) { Array($0.prefix(n)) }
        return (Self.name(i.dataType), bytes)
    }

    public func read(_ key: String) -> Value? {
        guard let (type, b) = readRaw(key) else { return nil }
        return Self.decode(type: type, bytes: b)
    }

    public func double(_ key: String) -> Double? { read(key)?.double }

    static func decode(type: String, bytes b: [UInt8]) -> Value {
        switch type {
        case "flt " where b.count >= 4:
            let v = b.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            return v.isFinite ? .float(Double(v)) : .raw(b)
        case "sp78" where b.count >= 2:
            // Signed fixed point, 7 integer bits and 8 fraction bits, big endian (Intel temperatures).
            return .float(Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256)
        case "fpe2" where b.count >= 2:
            // Unsigned fixed point, 14 integer bits and 2 fraction bits, big endian (Intel fans).
            return .float(Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4)
        case "ui8 ", "ui16", "ui32", "ui64":
            return .uint(b.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        default:
            return .raw(b)
        }
    }

    public enum WriteError: Error, CustomStringConvertible {
        case noKey(String), badType(String, String), failed(String, kern_return_t)
        public var description: String {
            switch self {
            case .noKey(let k): return "SMC has no key \(k)"
            case .badType(let k, let t): return "Cannot encode a value for \(k) of type \(t)"
            case .failed(let k, let r): return "SMC write to \(k) failed (\(String(format: "0x%x", r))). Writes need root."
            }
        }
    }

    /// Writes a number, encoded for the key's own type. Needs root.
    public func write(_ key: String, _ value: Double) throws {
        lock.lock(); defer { lock.unlock() }
        let k = Self.fourcc(key)
        guard let i = info(k) else { throw WriteError.noKey(key) }
        let type = Self.name(i.dataType)
        var bytes: [UInt8]
        switch type {
        case "flt ":
            bytes = withUnsafeBytes(of: Float(value)) { Array($0) }
        case "fpe2":
            let v = UInt16(max(0, min(16383, value)) * 4)
            bytes = [UInt8(v >> 8), UInt8(v & 0xff)]
        case "ui8 ":
            bytes = [UInt8(max(0, min(255, value)))]
        case "ui16":
            let v = UInt16(max(0, min(65535, value))); bytes = [UInt8(v >> 8), UInt8(v & 0xff)]
        default:
            throw WriteError.badType(key, type)
        }
        var p = Param(); p.key = k; p.info.dataSize = i.dataSize; p.data8 = Selector.write.rawValue
        bytes += Array(repeating: 0, count: 32 - bytes.count)
        withUnsafeMutableBytes(of: &p.bytes) { dst in for (n, b) in bytes.enumerated() { dst[n] = b } }
        let r = call(&p)
        if r != kIOReturnSuccess { throw WriteError.failed(key, r) }
    }

    /// Every key name the SMC knows. Slow (thousands of calls): only for discovery.
    public func allKeys() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let countKey = Self.fourcc("#KEY")
        guard let ci = info(countKey) else { return [] }
        var p = Param(); p.key = countKey; p.info.dataSize = ci.dataSize; p.data8 = Selector.read.rawValue
        guard call(&p) == kIOReturnSuccess else { return [] }
        let count = withUnsafeBytes(of: p.bytes) { b in UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]) }
        var keys: [String] = []
        for i in 0..<min(count, 10_000) {
            var k = Param(); k.data8 = Selector.index.rawValue; k.data32 = i
            if call(&k) == kIOReturnSuccess { keys.append(Self.name(k.key)) }
        }
        return keys
    }
}
