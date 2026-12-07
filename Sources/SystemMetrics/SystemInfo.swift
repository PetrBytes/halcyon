import Darwin
import Foundation

/// Facts about this Mac that don't change while the app runs (plus uptime).
public enum SystemInfo {
    /// "Apple M3 Pro", or the Intel CPU's brand string.
    public static let chipName: String = Sysctl.string("machdep.cpu.brand_string") ?? "Mac"
    /// Model identifier such as "Mac15,6".
    public static let modelIdentifier: String = Sysctl.string("hw.model") ?? ""
    public static let physicalMemory: UInt64 = UInt64(Sysctl.integer("hw.memsize") ?? 0)
    public static let logicalCores: Int = Sysctl.integer("hw.logicalcpu") ?? ProcessInfo.processInfo.processorCount
    public static let performanceCores: Int = Sysctl.integer("hw.perflevel0.logicalcpu") ?? 0
    public static let efficiencyCores: Int = Sysctl.integer("hw.perflevel1.logicalcpu") ?? 0
    public static let isAppleSilicon: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()

    /// When the Mac last started.
    public static var bootDate: Date? {
        guard let tv = Sysctl.value("kern.boottime", as: timeval.self, initial: timeval()), tv.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    /// Time since the Mac started, including time asleep (like the `uptime` command).
    public static var uptime: TimeInterval {
        bootDate.map { Date().timeIntervalSince($0) } ?? ProcessInfo.processInfo.systemUptime
    }
}
