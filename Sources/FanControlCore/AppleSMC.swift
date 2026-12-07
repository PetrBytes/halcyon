#if canImport(IOKit)
import Foundation
import IOKit

/// Real connection to the SMC through the AppleSMC kernel driver.
///
/// Reads work as a normal user. Writes need root (that's what the helper is for).
/// Not thread-safe by itself; calls are serialized with a lock.
public final class AppleSMC: SMCDevice {
    private var connection: io_connect_t = 0
    private var infoCache: [String: SMCKeyInfo] = [:]
    private let lock = NSLock()

    /// IOConnectCallStructMethod selector for "handle an SMC command".
    private static let kSMCHandleYPCEvent: UInt32 = 2

    public init() throws {
        var service: io_service_t = 0
        for name in ["AppleSMC", "AppleSMCKeysEndpoint"] {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
            if service != 0 { break }
        }
        guard service != 0 else { throw SMCError.notOpen }
        defer { IOObjectRelease(service) }
        let r = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard r == kIOReturnSuccess else { throw SMCError.ioKit(r) }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    private func call(_ input: SMCParam, key: String) throws -> SMCParam {
        var input = input
        var output = SMCParam()
        var outSize = SMCParam.size
        let r = input.raw.withUnsafeMutableBytes { inPtr in
            output.raw.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(connection, AppleSMC.kSMCHandleYPCEvent,
                                          inPtr.baseAddress, SMCParam.size,
                                          outPtr.baseAddress, &outSize)
            }
        }
        guard r == kIOReturnSuccess else { throw SMCError.ioKit(r) }
        if output.result == 0x84 { throw SMCError.keyNotFound(key) }
        guard output.result == 0 else { throw SMCError.result(key: key, code: output.result) }
        return output
    }

    public func keyInfo(_ key: String) throws -> SMCKeyInfo {
        lock.lock(); defer { lock.unlock() }
        return try keyInfoLocked(key)
    }

    private func keyInfoLocked(_ key: String) throws -> SMCKeyInfo {
        if let c = infoCache[key] { return c }
        var p = SMCParam()
        p.key = FourCC.from(key)
        p.command = SMCParam.Command.keyInfo.rawValue
        let out = try call(p, key: key)
        let info = SMCKeyInfo(size: Int(out.dataSize), type: FourCC.string(out.dataType),
                              attributes: out.dataAttributes)
        infoCache[key] = info
        return info
    }

    public func read(_ key: String) throws -> SMCValue {
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfoLocked(key)
        var p = SMCParam()
        p.key = FourCC.from(key)
        p.dataSize = UInt32(info.size)
        p.command = SMCParam.Command.readKey.rawValue
        let out = try call(p, key: key)
        return SMCValue(key: key, info: info, bytes: out.bytes)
    }

    public func write(_ key: String, bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfoLocked(key)
        var p = SMCParam()
        p.key = FourCC.from(key)
        p.dataSize = UInt32(info.size)
        p.command = SMCParam.Command.writeKey.rawValue
        p.bytes = Array(bytes.prefix(info.size))
        _ = try call(p, key: key)
    }

    public func keyCount() throws -> Int {
        Int(try readDouble("#KEY"))
    }

    public func key(at index: Int) throws -> String {
        lock.lock(); defer { lock.unlock() }
        var p = SMCParam()
        p.command = SMCParam.Command.keyAtIndex.rawValue
        p.data32 = UInt32(index)
        let out = try call(p, key: "#\(index)")
        return FourCC.string(out.key)
    }
}
#endif
