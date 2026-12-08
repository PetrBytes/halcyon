import CSMART
import Darwin
import Foundation
import IOKit
import Observation

/// A mounted volume (Macintosh HD, an external drive, a disk image...).
public struct VolumeInfo: Identifiable, Equatable, Sendable {
    public var id: String { path }
    /// Mount point, e.g. "/" or "/Volumes/Backup".
    public let path: String
    public let name: String
    /// Short file system name: "APFS", "HFS+", "ExFAT", "FAT32"...
    public let format: String
    public let isInternal: Bool
    public let isRoot: Bool
    public let isEjectable: Bool
    /// BSD device the volume is mounted from, e.g. "disk3s1s1".
    public let bsdName: String?
    public let total: UInt64
    /// Free right now.
    public let free: UInt64
    /// Free plus purgeable space macOS clears on demand (Finder's "Available").
    public let available: UInt64

    public init(path: String, name: String, format: String, isInternal: Bool, isRoot: Bool, isEjectable: Bool,
                bsdName: String?, total: UInt64, free: UInt64, available: UInt64) {
        self.path = path; self.name = name; self.format = format; self.isInternal = isInternal
        self.isRoot = isRoot; self.isEjectable = isEjectable; self.bsdName = bsdName
        self.total = total; self.free = free; self.available = available
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var used: UInt64 { total > free ? total - free : 0 }
    public var purgeable: UInt64 { available > free ? available - free : 0 }
    public var usedFraction: Double { total > 0 ? Swift.min(1, Double(used) / Double(total)) : 0 }
}

/// NVMe SMART health of a drive.
public struct DriveHealth: Equatable, Sendable {
    /// False if the drive reports any critical warning (spare space, temperature, reliability...).
    public let verified: Bool
    public let temperature: Double?
    /// Wear estimate 0...1 (can pass 1 on a drive used beyond its rated endurance).
    public let wear: Double
    public var health: Double { Swift.max(0, 1 - wear) }
    public let availableSpare: Double
    public let bytesRead: Double
    public let bytesWritten: Double
    public let powerCycles: Int
    public let powerOnHours: Int
    public let unsafeShutdowns: Int
    public let mediaErrors: Int
}

/// Volumes, live read/write speed of the selected volume's drive, and its SMART health.
///
/// Every second it reads two counters from the drive's IOBlockStorageDriver. The volume list
/// refreshes every 10 seconds (or on `refreshVolumes()`), SMART every 2 minutes.
@MainActor @Observable
public final class DiskMonitor: Monitor {
    public static let shared = DiskMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(1))

    public private(set) var volumes: [VolumeInfo] = []
    public private(set) var selectedPath: String?
    /// The volume shown in detail: the chosen one, else the startup disk.
    public var selected: VolumeInfo? { volumes.first { $0.path == selectedPath } ?? volumes.first }

    /// Throughput of the selected volume's drive, bytes per second.
    public private(set) var readRate: Double = 0
    public private(set) var writeRate: Double = 0
    public private(set) var readHistory = MetricHistory(capacity: 60)
    public private(set) var writeHistory = MetricHistory(capacity: 60)
    /// Bytes that drive has read and written since the Mac started.
    public private(set) var bytesReadSinceBoot: UInt64?
    public private(set) var bytesWrittenSinceBoot: UInt64?
    /// Bytes that drive has read and written since Halcyon started (from its first sample).
    public private(set) var sessionRead: UInt64?
    public private(set) var sessionWritten: UInt64?
    /// SMART data of the selected drive; nil until read, or when the drive doesn't offer it.
    public private(set) var health: DriveHealth?
    /// True once SMART was tried for the selected drive (tells "unavailable" from "loading").
    public private(set) var healthChecked = false

    /// Made-up SMART readings for CI screenshots (`HALCYON_DEBUG_DEMO_METRICS`): the runner's
    /// virtual disk has none.
    @ObservationIgnored public var demo = false
    @ObservationIgnored private let io = DiskIOReader()
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var volumesDue = true
    @ObservationIgnored private var last: (disk: String, read: UInt64, written: UInt64, at: UInt64)?
    @ObservationIgnored private var healthDisk: String?
    @ObservationIgnored private var healthAt: UInt64 = 0
    @ObservationIgnored private var sessionBase: [String: (read: UInt64, written: UInt64)] = [:]

    private init() {
        schedule.onStart = { [weak self] in
            self?.volumesDue = true
            self?.resetActivity()
        }
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    public func select(_ path: String) {
        guard path != selectedPath else { return }
        selectedPath = path
        resetActivity()
        schedule.sampleNow()
    }

    /// Re-reads the volume list on the next sample (after mounting or ejecting something).
    public func refreshVolumes() {
        volumesDue = true
        schedule.sampleNow()
    }

    private func resetActivity() {
        last = nil
        readRate = 0
        writeRate = 0
        readHistory.removeAll()
        writeHistory.removeAll()
    }

    private struct Sample {
        var volumes: [VolumeInfo]?
        var disk: String?
        var totals: (read: UInt64, written: UInt64)?
        var health: DriveHealth??
        var at: UInt64
    }

    private func refresh() async {
        let readVolumes = volumesDue || volumes.isEmpty || tick % 10 == 0
        volumesDue = false
        tick &+= 1
        let wantedPath = selectedPath
        let known = selected
        let io = self.io
        let lastHealthDisk = healthDisk
        let healthStale = monotonicNanoseconds() &- healthAt > 120_000_000_000
        let sample = await MetricsQueue.run { () -> Sample in
            let list = readVolumes ? VolumeReader.read() : nil
            let target = list.map { l in l.first { $0.path == wantedPath } ?? l.first } ?? known
            let disk = target?.bsdName
            var s = Sample(volumes: list, disk: disk, totals: nil, health: nil, at: monotonicNanoseconds())
            if let disk {
                s.totals = io.totals(bsdName: disk)
                if disk != lastHealthDisk || healthStale { s.health = .some(SMARTReader.read(bsdName: disk)) }
            }
            return s
        }
        if let list = sample.volumes, list != volumes {
            volumes = list
            if let path = selectedPath, !list.contains(where: { $0.path == path }) { selectedPath = nil }
        }
        if let checked = sample.health {
            if checked != health { health = checked }
            healthChecked = true
            healthDisk = sample.disk
            healthAt = monotonicNanoseconds()
        } else if sample.disk != healthDisk, healthChecked {
            healthChecked = false
        }
        if demo, health == nil {
            health = DriveHealth(verified: true, temperature: 33, wear: 0.02, availableSpare: 1,
                                 bytesRead: 48.6e12, bytesWritten: 21.3e12, powerCycles: 377,
                                 powerOnHours: 2_514, unsafeShutdowns: 11, mediaErrors: 0)
            healthChecked = true
        }
        guard let disk = sample.disk, let totals = sample.totals else {
            if bytesReadSinceBoot != nil { bytesReadSinceBoot = nil; bytesWrittenSinceBoot = nil }
            if sessionRead != nil { sessionRead = nil; sessionWritten = nil }
            return
        }
        bytesReadSinceBoot = totals.read
        bytesWrittenSinceBoot = totals.written
        if let base = sessionBase[disk], totals.read >= base.read, totals.written >= base.written {
            let r = totals.read - base.read, w = totals.written - base.written
            if r != sessionRead { sessionRead = r }
            if w != sessionWritten { sessionWritten = w }
        } else {
            sessionBase[disk] = (totals.read, totals.written)
            sessionRead = 0
            sessionWritten = 0
        }
        if let last, last.disk == disk, sample.at > last.at {
            let seconds = Double(sample.at - last.at) / 1e9
            let r = Double(totals.read &- last.read) / seconds
            let w = Double(totals.written &- last.written) / seconds
            // Counters only grow; a smaller value means the disk was swapped. Skip that one.
            if totals.read >= last.read, totals.written >= last.written {
                readRate = r
                writeRate = w
                readHistory.append(r)
                writeHistory.append(w)
            }
        }
        last = (disk, totals.read, totals.written, sample.at)
    }
}

enum VolumeReader {
    static let keys: [URLResourceKey] = [
        .volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey, .volumeIsEjectableKey,
        .volumeIsRemovableKey, .volumeIsRootFileSystemKey, .volumeLocalizedFormatDescriptionKey,
        .volumeIsLocalKey, .volumeIsBrowsableKey,
    ]

    /// Local, visible volumes: the startup disk first, then other internal ones, then external.
    static func read() -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        var result: [VolumeInfo] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.volumeIsLocal ?? true, v.volumeIsBrowsable ?? true,
                  let total = v.volumeTotalCapacity, total > 0 else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (url.path == "/")
            let isInternal = v.volumeIsInternal ?? isRoot
            let free = UInt64(Swift.max(0, v.volumeAvailableCapacity ?? 0))
            let important = UInt64(Swift.max(0, v.volumeAvailableCapacityForImportantUsage ?? Int64(free)))
            let ejectable = !isRoot && ((v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false) || !isInternal)
            result.append(VolumeInfo(
                path: url.path, name: v.volumeLocalizedName ?? v.volumeName ?? url.lastPathComponent,
                format: shortFormat(v.volumeLocalizedFormatDescription), isInternal: isInternal, isRoot: isRoot,
                isEjectable: ejectable, bsdName: bsdName(mountedAt: url.path), total: UInt64(total),
                free: free, available: Swift.max(important, free)))
        }
        return result.sorted { a, b in
            if a.isRoot != b.isRoot { return a.isRoot }
            if a.isInternal != b.isInternal { return a.isInternal }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func bsdName(mountedAt path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let device = withUnsafeBytes(of: fs.f_mntfromname) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return device.hasPrefix("/dev/") ? String(device.dropFirst(5)) : nil
    }

    static func shortFormat(_ description: String?) -> String {
        guard let d = description, !d.isEmpty else { return "" }
        if d.contains("APFS") { return "APFS" }
        if d.contains("Mac OS Extended") { return "HFS+" }
        if d.localizedCaseInsensitiveContains("exfat") { return "ExFAT" }
        if d.contains("MS-DOS") || d.contains("FAT32") { return "FAT32" }
        if d.contains("NTFS") { return "NTFS" }
        return d
    }
}

/// Cumulative bytes read and written by the physical drive behind a BSD name, from its
/// IOBlockStorageDriver "Statistics". Driver objects are cached. Only used on `MetricsQueue`.
final class DiskIOReader: @unchecked Sendable {
    private var drivers: [String: io_registry_entry_t] = [:]

    deinit { for driver in drivers.values { IOObjectRelease(driver) } }

    func totals(bsdName: String) -> (read: UInt64, written: UInt64)? {
        var driver = drivers[bsdName] ?? 0
        if driver == 0 {
            guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
            let media = IOServiceGetMatchingService(kIOMainPortDefault, match)
            guard media != 0 else { return nil }
            driver = IOKitUtil.ancestor(of: media, conformingTo: "IOBlockStorageDriver")
            IOObjectRelease(media)
            guard driver != 0 else { return nil }
            drivers[bsdName] = driver
        }
        guard let stats = IOKitUtil.property(driver, "Statistics") as? [String: Any] else {
            // The drive went away: forget it so a new one with this name is looked up again.
            IOObjectRelease(driver)
            drivers[bsdName] = nil
            return nil
        }
        let read = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
        let written = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        return (read, written)
    }
}

enum SMARTReader {
    /// NVMe drives only (every Mac with an internal SSD since 2016). Nil for SATA, USB sticks,
    /// disk images, or when macOS refuses.
    static func read(bsdName: String) -> DriveHealth? {
        var raw = HalcyonSMART()
        guard halcyon_read_nvme_smart(bsdName, &raw) else { return nil }
        let unit = 512_000.0   // an NVMe "data unit" is 1000 sectors of 512 bytes
        let kelvin = Double(raw.temperatureKelvin)
        return DriveHealth(
            verified: raw.criticalWarning == 0,
            temperature: (200...400).contains(kelvin) ? kelvin - 273.15 : nil,
            wear: Double(raw.percentageUsed) / 100,
            availableSpare: Double(raw.availableSpare) / 100,
            bytesRead: raw.dataUnitsRead * unit,
            bytesWritten: raw.dataUnitsWritten * unit,
            powerCycles: whole(raw.powerCycles),
            powerOnHours: whole(raw.powerOnHours),
            unsafeShutdowns: whole(raw.unsafeShutdowns),
            mediaErrors: whole(raw.mediaErrors))
    }

    private static func whole(_ value: Double) -> Int {
        value.isFinite ? Int(Swift.min(Swift.max(value, 0), 1e15)) : 0
    }
}
