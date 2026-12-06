import Foundation

// MARK: - Four-character codes
//
// The SMC (System Management Controller) is a small chip/firmware block that
// owns fans, temperature sensors, power, etc. You talk to it with 4-character
// "keys" like "TC0P" (CPU temperature) or "F0Ac" (fan 0 actual RPM). Each key
// has a data type, also a 4-char code, like "flt " (32-bit float) or "fpe2"
// (16-bit fixed point). A FourCC is just those 4 ASCII bytes packed into a
// UInt32, big-endian, e.g. "TC0P" -> 0x54_43_30_50.

public enum FourCC {
    public static func from(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        let bytes = Array(s.utf8)
        for i in 0..<4 { v = (v << 8) | UInt32(i < bytes.count ? bytes[i] : 0x20) }
        return v
    }

    public static func string(_ v: UInt32) -> String {
        let b = [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        return String(decoding: b.map { (0x20...0x7E).contains($0) ? $0 : 0x3F }, as: UTF8.self)
    }
}

/// What the SMC tells us about a key: how many bytes and what type.
public struct SMCKeyInfo: Equatable, Sendable {
    public var size: Int
    public var type: String      // e.g. "flt ", "fpe2", "ui8 "
    public var attributes: UInt8

    public init(size: Int, type: String, attributes: UInt8 = 0) {
        self.size = size; self.type = type; self.attributes = attributes
    }
}

/// A raw value read from the SMC plus its type, with helpers to convert.
public struct SMCValue: Equatable, Sendable {
    public var key: String
    public var info: SMCKeyInfo
    public var bytes: [UInt8]

    public init(key: String, info: SMCKeyInfo, bytes: [UInt8]) {
        self.key = key; self.info = info; self.bytes = Array(bytes.prefix(info.size))
    }

    /// Numeric interpretation, or nil if the type isn't numeric/known.
    public var double: Double? { SMCCodec.decode(type: info.type, bytes: bytes) }

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }
}

public enum SMCError: Error, Equatable, CustomStringConvertible {
    /// IOKit call failed (kern_return_t / IOReturn).
    case ioKit(Int32)
    /// SMC firmware returned a non-zero result byte.
    /// 0x84 = key not found, 0x82 = refused (e.g. thermalmonitord owns the fans on M3+).
    case result(key: String, code: UInt8)
    case keyNotFound(String)
    case badType(key: String, type: String)
    case notOpen

    public var description: String {
        switch self {
        case .ioKit(let r): return String(format: "IOKit error 0x%08x%@", r,
                                          r == Int32(bitPattern: 0xE00002C1) ? " (not privileged: needs root)" : "")
        case .result(let k, let c): return String(format: "SMC result 0x%02x for key %@", c, k)
        case .keyNotFound(let k): return "SMC key \(k) not found"
        case .badType(let k, let t): return "Unsupported SMC type '\(t)' for key \(k)"
        case .notOpen: return "SMC connection is not open"
        }
    }
}

// MARK: - Encoding / decoding SMC data types

public enum SMCCodec {
    private static func hexDigit(_ c: Character) -> Int? { c.hexDigitValue }

    /// Decode bytes of a given SMC type into a number.
    ///
    /// - "flt " : IEEE-754 float, little-endian (Apple Silicon RPMs and temps)
    /// - "fpXY" : unsigned fixed point, Y fractional bits (hex). "fpe2" = 14.2 (Intel RPMs)
    /// - "spXY" : signed fixed point, Y fractional bits. "sp78" = 8.8 (Intel temps)
    /// - "ui8 " / "ui16" / "ui32" / "si8 " / "si16" / "si32": big-endian integers
    /// - "flag" : 0 or 1
    public static func decode(type: String, bytes b: [UInt8]) -> Double? {
        let t = Array(type)
        guard t.count == 4 else { return nil }
        switch type {
        case "flt ":
            guard b.count >= 4 else { return nil }
            let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            return Double(Float(bitPattern: bits))
        case "ui8 ", "flag", "char":
            return b.isEmpty ? nil : Double(b[0])
        case "si8 ":
            return b.isEmpty ? nil : Double(Int8(bitPattern: b[0]))
        case "ui16":
            return b.count >= 2 ? Double(be16(b)) : nil
        case "si16":
            return b.count >= 2 ? Double(Int16(bitPattern: be16(b))) : nil
        case "ui32":
            return b.count >= 4 ? Double(be32(b)) : nil
        case "si32":
            return b.count >= 4 ? Double(Int32(bitPattern: be32(b))) : nil
        default:
            break
        }
        // fpXY / spXY fixed point, 2 bytes, big-endian.
        if (t[0] == "f" && t[1] == "p") || (t[0] == "s" && t[1] == "p"), b.count >= 2,
           let frac = hexDigit(t[3]) {
            let raw = be16(b)
            let scale = Double(1 << frac)
            return t[0] == "s" ? Double(Int16(bitPattern: raw)) / scale : Double(raw) / scale
        }
        return nil
    }

    /// Encode a number into `size` bytes of the given SMC type (for writes).
    public static func encode(_ value: Double, type: String, size: Int) -> [UInt8]? {
        let t = Array(type)
        guard t.count == 4 else { return nil }
        var out: [UInt8]
        switch type {
        case "flt ":
            let bits = Float(value).bitPattern
            out = [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)]
        case "ui8 ", "flag", "si8 ":
            out = [UInt8(truncatingIfNeeded: Int(value.rounded()))]
        case "ui16", "si16":
            let v = UInt16(truncatingIfNeeded: Int(value.rounded()))
            out = [UInt8(v >> 8), UInt8(v & 0xFF)]
        case "ui32", "si32":
            let v = UInt32(truncatingIfNeeded: Int(value.rounded()))
            out = [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        default:
            guard (t[0] == "f" || t[0] == "s") && t[1] == "p", let frac = hexDigit(t[3]) else { return nil }
            let scaled = Int((value * Double(1 << frac)).rounded())
            let v = UInt16(truncatingIfNeeded: scaled)
            out = [UInt8(v >> 8), UInt8(v & 0xFF)]
        }
        if out.count < size { out += [UInt8](repeating: 0, count: size - out.count) }
        return Array(out.prefix(size))
    }

    static func be16(_ b: [UInt8]) -> UInt16 { UInt16(b[0]) << 8 | UInt16(b[1]) }
    static func be32(_ b: [UInt8]) -> UInt32 {
        UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }
}

// MARK: - The SMC device abstraction

/// Anything that can read/write SMC keys. The real one is `AppleSMC` (IOKit);
/// tests use a fake. Like a Java interface so the fan logic is testable on any OS.
public protocol SMCDevice: AnyObject {
    func keyInfo(_ key: String) throws -> SMCKeyInfo
    func read(_ key: String) throws -> SMCValue
    func write(_ key: String, bytes: [UInt8]) throws
    /// Total number of keys ("#KEY").
    func keyCount() throws -> Int
    /// Name of the key at an index, for enumeration.
    func key(at index: Int) throws -> String
}

public extension SMCDevice {
    func hasKey(_ key: String) -> Bool { (try? keyInfo(key)) != nil }

    func readDouble(_ key: String) throws -> Double {
        let v = try read(key)
        guard let d = v.double else { throw SMCError.badType(key: key, type: v.info.type) }
        return d
    }

    /// Write a number, encoded according to the key's own type.
    func writeDouble(_ key: String, _ value: Double) throws {
        let info = try keyInfo(key)
        guard let bytes = SMCCodec.encode(value, type: info.type, size: info.size) else {
            throw SMCError.badType(key: key, type: info.type)
        }
        try write(key, bytes: bytes)
    }
}
