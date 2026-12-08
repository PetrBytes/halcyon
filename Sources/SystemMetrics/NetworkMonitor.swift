import Darwin
import Foundation
import Observation
import SystemConfiguration

/// The Mac's network: download and upload speed over its real interfaces (Wi-Fi, Ethernet;
/// not VPN tunnels, which carry the same bytes again, or loopback), the main interface and its
/// local address, and how long a ping takes to come back.
///
/// Every second it reads the interface byte counters (one `getifaddrs` call). The main
/// interface is looked up every 10 seconds, the ping sent every 5, and only while
/// `pingEnabled`.
@MainActor @Observable
public final class NetworkMonitor: Monitor {
    public static let shared = NetworkMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    /// Bytes per second over the real interfaces.
    public private(set) var downloadRate: Double = 0
    public private(set) var uploadRate: Double = 0
    public private(set) var downloadHistory = MetricHistory(capacity: 60)
    public private(set) var uploadHistory = MetricHistory(capacity: 60)
    /// The interface macOS sends traffic through ("en0"), its kind ("Wi-Fi") and IPv4 address.
    public private(set) var primaryInterface: String?
    public private(set) var interfaceName: String?
    public private(set) var localAddress: String?
    /// False when macOS has no route to the internet.
    public private(set) var isOnline = true
    /// Round trip of the last ping in milliseconds; nil before the first or when none came back.
    public private(set) var latency: Double?
    public private(set) var latencyHistory = MetricHistory(capacity: 30)
    /// Bytes received and sent since Halcyon started (counted from its first sample).
    public private(set) var sessionReceived: UInt64 = 0
    public private(set) var sessionSent: UInt64 = 0

    /// Ping `pingHost` every 5 seconds while sampling. Set by the views that show it.
    @ObservationIgnored public var pingEnabled = false
    /// An IPv4 address. Cloudflare's resolver answers pings quickly almost everywhere.
    @ObservationIgnored public var pingHost = "1.1.1.1"

    @ObservationIgnored private var last: (received: UInt64, sent: UInt64, at: UInt64)?
    @ObservationIgnored private var tick = 0
    /// The counters at Halcyon's first sample. Interface counters only grow (until an interface
    /// goes away), so the session totals cost nothing while nobody watches.
    @ObservationIgnored private var sessionBase: (received: UInt64, sent: UInt64)?
    @ObservationIgnored private var sessionCarry: (received: UInt64, sent: UInt64) = (0, 0)

    private init() {
        schedule.onStart = { [weak self] in
            guard let self else { return }
            last = nil
            tick = 0
            downloadRate = 0
            uploadRate = 0
            downloadHistory.removeAll()
            uploadHistory.removeAll()
        }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private struct Sample: Sendable {
        var received: UInt64
        var sent: UInt64
        var at: UInt64
        var primary: PrimaryInterface??
        var latency: Double??
    }

    private func refresh() async {
        let readPrimary = tick % 10 == 0
        let ping = pingEnabled && tick % 5 == 0 ? pingHost : nil
        tick &+= 1
        let sample = await MetricsQueue.run { () -> Sample in
            let totals = InterfaceCounters.read()
            return Sample(received: totals.received, sent: totals.sent, at: monotonicNanoseconds(),
                          primary: readPrimary ? .some(PrimaryInterface.read()) : nil,
                          latency: ping.map { .some(Pinger.ping($0)) } ?? nil)
        }
        if let previous = last, sample.at > previous.at {
            let seconds = Double(sample.at - previous.at) / 1e9
            let down = Double(sample.received &- previous.received) / seconds
            let up = Double(sample.sent &- previous.sent) / seconds
            // A counter that went backwards (an interface went away) would read as a huge jump.
            let downRate = sample.received >= previous.received ? down : 0
            let upRate = sample.sent >= previous.sent ? up : 0
            if downRate != downloadRate { downloadRate = downRate }
            if upRate != uploadRate { uploadRate = upRate }
            downloadHistory.append(downRate)
            uploadHistory.append(upRate)
        }
        last = (sample.received, sample.sent, sample.at)
        if let base = sessionBase, sample.received >= base.received, sample.sent >= base.sent {
            let received = sessionCarry.received + (sample.received - base.received)
            let sent = sessionCarry.sent + (sample.sent - base.sent)
            if received != sessionReceived { sessionReceived = received }
            if sent != sessionSent { sessionSent = sent }
        } else {
            // First sample, or a counter went backwards: keep what was counted and go on from here.
            sessionCarry = (sessionReceived, sessionSent)
            sessionBase = (sample.received, sample.sent)
        }
        if let primary = sample.primary {
            let online = primary != nil
            if online != isOnline { isOnline = online }
            if primary?.bsdName != primaryInterface { primaryInterface = primary?.bsdName }
            if primary?.displayName != interfaceName { interfaceName = primary?.displayName }
            if primary?.address != localAddress { localAddress = primary?.address }
        }
        if let result = sample.latency {
            if result != latency { latency = result }
            if let result { latencyHistory.append(result) }
        }
    }
}

/// Bytes received and sent since boot over the real (en*) interfaces that are up.
enum InterfaceCounters {
    static func read() -> (received: UInt64, sent: UInt64) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return (0, 0) }
        defer { freeifaddrs(list) }
        var received: UInt64 = 0, sent: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.pointee.ifa_data else { continue }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }   // Wi-Fi, Ethernet, Thunderbolt Ethernet
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            received &+= UInt64(counters.ifi_ibytes)
            sent &+= UInt64(counters.ifi_obytes)
        }
        return (received, sent)
    }
}

/// The interface macOS routes traffic through.
struct PrimaryInterface: Equatable, Sendable {
    var bsdName: String
    var displayName: String?
    var address: String?

    /// Nil when there is no route out (offline).
    static func read() -> PrimaryInterface? {
        guard let store = SCDynamicStoreCreate(nil, "Halcyon" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let name = global["PrimaryInterface"] as? String else { return nil }
        var display: String?
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for interface in all where SCNetworkInterfaceGetBSDName(interface) as String? == name {
                display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            }
        }
        return PrimaryInterface(bsdName: name, displayName: display, address: ipv4Address(of: name))
    }

    private static func ipv4Address(of interface: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.pointee.ifa_name) == interface else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}

/// One ICMP echo over an unprivileged datagram socket (no helper or root needed).
enum Pinger {
    /// Round trip to `host` (an IPv4 address) in milliseconds, or nil after `timeout`.
    static func ping(_ host: String, timeout: TimeInterval = 1) -> Double? {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, host, &target.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var wait = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        // Echo request: type 8, code 0, checksum, identifier, sequence, then a little payload.
        let sequence = UInt16.random(in: 1...UInt16.max)
        let identifier = UInt16(truncatingIfNeeded: getpid())
        var packet: [UInt8] = [8, 0, 0, 0,
                               UInt8(identifier >> 8), UInt8(identifier & 0xFF),
                               UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        packet += Array("Halcyon!".utf8)
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)

        let start = monotonicNanoseconds()
        let sent = packet.withUnsafeBytes { bytes in
            withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == packet.count else { return nil }
        var reply = [UInt8](repeating: 0, count: 256)
        let deadline = start + UInt64(timeout * 1e9)
        while monotonicNanoseconds() < deadline {
            let count = recv(fd, &reply, reply.count, 0)
            guard count > 0 else { return nil }   // timed out
            // macOS hands datagram ICMP sockets the IP header too; skip it when it's there.
            let header = reply[0] >> 4 == 4 ? Int(reply[0] & 0x0F) * 4 : 0
            guard count >= header + 8 else { continue }
            let type = reply[header]
            let echoed = UInt16(reply[header + 6]) << 8 | UInt16(reply[header + 7])
            if type == 0, echoed == sequence {
                return Double(monotonicNanoseconds() - start) / 1e6
            }
        }
        return nil
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum &+= UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
            index += 2
        }
        if index < bytes.count { sum &+= UInt32(bytes[index]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) &+ (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }
}
