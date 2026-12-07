import Foundation
@testable import FanControlCore

/// In-memory SMC for tests. Can simulate the M3/M4 behavior where mode writes
/// are refused (0x82) until Ftst = 1.
final class FakeSMC: SMCDevice {
    var store: [String: SMCValue] = [:]
    var order: [String] = []
    var requireFtst = false
    var writes: [(String, Double?)] = []

    func set(_ key: String, _ type: String, _ size: Int, _ value: Double) {
        let info = SMCKeyInfo(size: size, type: type)
        store[key] = SMCValue(key: key, info: info, bytes: SMCCodec.encode(value, type: type, size: size)!)
        if !order.contains(key) { order.append(key) }
    }

    func keyInfo(_ key: String) throws -> SMCKeyInfo {
        guard let v = store[key] else { throw SMCError.keyNotFound(key) }
        return v.info
    }
    func read(_ key: String) throws -> SMCValue {
        guard let v = store[key] else { throw SMCError.keyNotFound(key) }
        return v
    }
    func write(_ key: String, bytes: [UInt8]) throws {
        guard let v = store[key] else { throw SMCError.keyNotFound(key) }
        let isMode = key.hasSuffix("Md") || key.hasSuffix("md")
        if requireFtst && isMode && (try? readDouble("Ftst")) != 1 {
            throw SMCError.result(key: key, code: 0x82)
        }
        let nv = SMCValue(key: key, info: v.info, bytes: bytes)
        store[key] = nv
        writes.append((key, nv.double))
    }
    func keyCount() throws -> Int { order.count }
    func key(at index: Int) throws -> String { order[index] }

    static func appleSilicon(fans: Int = 2, m3: Bool = false) -> FakeSMC {
        let s = FakeSMC()
        s.set("FNum", "ui8 ", 1, Double(fans))
        for i in 0..<fans {
            s.set("F\(i)Ac", "flt ", 4, 1500)
            s.set("F\(i)Mn", "flt ", 4, 1200)
            s.set("F\(i)Mx", "flt ", 4, 5800)
            s.set("F\(i)Tg", "flt ", 4, 1500)
            s.set("F\(i)Md", "ui8 ", 1, m3 ? 3 : 0)
        }
        if m3 { s.set("Ftst", "ui8 ", 1, 0); s.requireFtst = true }
        s.set("Tp01", "flt ", 4, 61.5)
        s.set("Tg05", "flt ", 4, 48)
        s.set("TB1T", "flt ", 4, 30)
        s.set("Tzzz", "flt ", 4, 0)       // implausible: filtered out
        return s
    }

    static func intel() -> FakeSMC {
        let s = FakeSMC()
        s.set("FNum", "ui8 ", 1, 1)
        s.set("F0Ac", "fpe2", 2, 2000)
        s.set("F0Mn", "fpe2", 2, 1300)
        s.set("F0Mx", "fpe2", 2, 6200)
        s.set("F0Tg", "fpe2", 2, 2000)
        s.set("FS! ", "ui16", 2, 0)
        s.set("TC0P", "sp78", 2, 55.25)
        return s
    }
}
