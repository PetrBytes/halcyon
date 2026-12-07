import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Tiny POSIX Unix-domain-socket helpers (the C API, wrapped).
public enum UnixSocket {
    static func makeAddress(_ path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    /// Set send/receive timeouts on a socket.
    static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        let len = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, len)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, len)
        #if canImport(Darwin)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// Read until "\n" or EOF. Returns nil on error/timeout before any data.
    static func readLine(_ fd: Int32, maxBytes: Int = 64 * 1024) -> Data? {
        var data = Data()
        var byte: UInt8 = 0
        while data.count < maxBytes {
            let n = read(fd, &byte, 1)
            if n <= 0 { return data.isEmpty ? nil : data }
            if byte == 0x0A { return data }
            data.append(byte)
        }
        return data
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }
}

/// Client side: one request per connection.
public final class HelperClient {
    public let socketPath: String
    /// Seconds to wait for an answer. Generous: the first manual write on
    /// M3/M4 can take several seconds while thermalmonitord lets go.
    public var timeout = 20

    public init(socketPath: String = HelperProtocol.socketPath) { self.socketPath = socketPath }

    public func send(_ req: HelperRequest) throws -> HelperResponse {
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
        guard fd >= 0 else { throw FanServiceError.helperUnavailable }
        defer { close(fd) }
        UnixSocket.setTimeout(fd, seconds: timeout)
        guard let made = UnixSocket.makeAddress(socketPath) else { throw FanServiceError.helperUnavailable }
        var addr = made.0
        let len = made.1
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
        }
        guard rc == 0 else { throw FanServiceError.helperUnavailable }

        var payload = try JSONEncoder().encode(req)
        payload.append(0x0A)
        guard UnixSocket.writeAll(fd, payload), let line = UnixSocket.readLine(fd) else {
            throw FanServiceError.helper("no response from helper")
        }
        let resp = try JSONDecoder().decode(HelperResponse.self, from: line)
        if !resp.ok { throw FanServiceError.helper(resp.error ?? "unknown error") }
        return resp
    }

    /// Helper version if it is running, else nil.
    public func ping() -> String? {
        (try? send(HelperRequest(cmd: .ping)))?.version
    }
}
