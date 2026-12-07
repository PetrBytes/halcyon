import Darwin
import XCTest
@testable import SystemMetrics

final class CPULoadTests: XCTestCase {
    func testLoadFromTicks() {
        // Two cores, (user, system, idle, nice) each.
        let before: [UInt32] = [100, 50, 850, 0, 0, 0, 1000, 0]
        let after: [UInt32] = [200, 100, 900, 0, 0, 0, 1100, 0]
        let load = CPULoadReader.load(previous: before, current: after)
        XCTAssertEqual(load.perCore, [0.75, 0])
        XCTAssertEqual(load.total, 150.0 / 300, accuracy: 1e-9)
        XCTAssertEqual(load.user, 100.0 / 300, accuracy: 1e-9)
        XCTAssertEqual(load.system, 50.0 / 300, accuracy: 1e-9)
    }

    func testCountersThatWrapAround() {
        let before: [UInt32] = [UInt32.max - 9, 0, 0, 0]
        let after: [UInt32] = [10, 0, 20, 0]   // 20 user ticks across the wrap, 20 idle
        XCTAssertEqual(CPULoadReader.load(previous: before, current: after).total, 0.5, accuracy: 1e-9)
    }

    func testMismatchedSnapshotsGiveNoCores() {
        let load = CPULoadReader.load(previous: [1, 2, 3, 4], current: [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertTrue(load.perCore.isEmpty)
        XCTAssertEqual(load.total, 0)
    }
}

final class MemoryStatsTests: XCTestCase {
    func testSplitsPagesLikeActivityMonitor() {
        var vm = vm_statistics64()
        vm.internal_page_count = 1000
        vm.purgeable_count = 100
        vm.wire_count = 200
        vm.compressor_page_count = 50
        vm.external_page_count = 300
        vm.free_count = 10
        let page: UInt64 = 16384
        let s = MemoryStats.from(vm, pageSize: page, total: 4096 * page)
        XCTAssertEqual(s.app, 900 * page)
        XCTAssertEqual(s.wired, 200 * page)
        XCTAssertEqual(s.compressed, 50 * page)
        XCTAssertEqual(s.cached, 400 * page)
        XCTAssertEqual(s.free, 10 * page)
        XCTAssertEqual(s.used, 1150 * page)
        XCTAssertEqual(s.usedFraction, 1150.0 / 4096, accuracy: 1e-9)
    }
}

final class ProcessTests: XCTestCase {
    func testRanking() {
        let a = ProcessUsage(pid: 10, name: "a", path: nil, bundleURL: nil, cpu: 0.5, memory: 100)
        let b = ProcessUsage(pid: 11, name: "b", path: nil, bundleURL: nil, cpu: 1.2, memory: 10)
        let c = ProcessUsage(pid: 12, name: "c", path: nil, bundleURL: nil, cpu: 0.5, memory: 900)
        XCTAssertEqual(ProcessMonitor.ranked([a, b, c], by: .cpu, count: 10).map(\.pid), [11, 12, 10])
        XCTAssertEqual(ProcessMonitor.ranked([a, b, c], by: .memory, count: 2).map(\.pid), [12, 10])
        XCTAssertEqual(ProcessMonitor.ranked([a, b, c], by: .cpu, count: -1).count, 0)
    }

    func testAppBundleOnlyForAnAppsMainExecutable() {
        XCTAssertEqual(ProcessReader.appBundle(forMainExecutable: "/Applications/Foo Bar.app/Contents/MacOS/Foo")?.path,
                       "/Applications/Foo Bar.app")
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        XCTAssertEqual(ProcessReader.appBundle(forMainExecutable: helper)?.lastPathComponent, "Google Chrome Helper.app")
        XCTAssertNil(ProcessReader.appBundle(forMainExecutable: "/Applications/Xcode.app/Contents/Developer/usr/bin/git"))
        XCTAssertNil(ProcessReader.appBundle(forMainExecutable: "/usr/bin/top"))
    }

    func testRefusesToSignalItselfOrLaunchd() {
        XCTAssertFalse(ProcessMonitor.terminate(pid: getpid()))
        XCTAssertFalse(ProcessMonitor.terminate(pid: 1))
    }
}

final class VolumeTests: XCTestCase {
    func testShortFormatNames() {
        XCTAssertEqual(VolumeReader.shortFormat("APFS (Case-sensitive, Encrypted)"), "APFS")
        XCTAssertEqual(VolumeReader.shortFormat("Mac OS Extended (Journaled)"), "HFS+")
        XCTAssertEqual(VolumeReader.shortFormat("ExFAT"), "ExFAT")
        XCTAssertEqual(VolumeReader.shortFormat("MS-DOS (FAT32)"), "FAT32")
        XCTAssertEqual(VolumeReader.shortFormat(nil), "")
    }

    func testUsedAndPurgeable() {
        let v = VolumeInfo(path: "/", name: "Macintosh HD", format: "APFS", isInternal: true, isRoot: true,
                           isEjectable: false, bsdName: "disk3s1s1", total: 494, free: 127, available: 136)
        XCTAssertEqual(v.used, 367)
        XCTAssertEqual(v.purgeable, 9)
        XCTAssertEqual(v.usedFraction, 367.0 / 494, accuracy: 1e-9)
    }
}

/// Runs every reader against the real machine (the CI runner is a Mac) and prints what it saw,
/// so the CI log shows real values. Only checks what every Mac, including a VM, must have.
final class LiveReaderTests: XCTestCase {
    func testReadersOnThisMac() throws {
        let kinds = CoreLayout.kinds()
        XCTAssertFalse(kinds.isEmpty)
        print("[metrics] chip:", SystemInfo.chipName, SystemInfo.modelIdentifier,
              "cores:", kinds.map(\.rawValue).joined(separator: ","))
        print("[metrics] uptime (h):", Int(SystemInfo.uptime / 3600), "boot:", SystemInfo.bootDate as Any)

        let load = try XCTUnwrap(CPULoadReader().sample())
        XCTAssertEqual(load.perCore.count, kinds.count)
        XCTAssertTrue((0...1).contains(load.total))
        print("[metrics] cpu:", load.total, "per core:", load.perCore.map { Int($0 * 100) })

        let (memory, pressure) = try XCTUnwrap(MemoryReader.read())
        XCTAssertGreaterThan(memory.total, 0)
        XCTAssertGreaterThan(memory.used, 0)
        print("[metrics] memory:", memory, "pressure:", pressure)

        print("[metrics] gpu:", GPUReader.utilization() as Any)

        let processes = ProcessReader().sample()
        XCTAssertTrue(processes.contains { $0.pid == getpid() }, "should at least see itself")
        for p in ProcessMonitor.ranked(processes, by: .cpu, count: 5) {
            print("[metrics] process:", p.pid, p.name, String(format: "%.1f%%", p.cpu * 100), p.memory, p.bundleURL?.path ?? "-")
        }

        let volumes = VolumeReader.read()
        XCTAssertFalse(volumes.isEmpty)
        XCTAssertTrue(volumes.first?.isRoot ?? false)
        for v in volumes { print("[metrics] volume:", v) }
        if let disk = volumes.first?.bsdName {
            print("[metrics] io:", DiskIOReader().totals(bsdName: disk) as Any)
            print("[metrics] smart:", SMARTReader.read(bsdName: disk) as Any)
        }
    }

    @MainActor
    func testMonitorsPublishWhileSubscribed() async throws {
        UserDefaults.standard.set(1, forKey: LivePace.key)
        defer { UserDefaults.standard.removeObject(forKey: LivePace.key) }
        let subs = [CPUMonitor.shared.subscribe(), MemoryMonitor.shared.subscribe(),
                    DiskMonitor.shared.subscribe(), ProcessMonitor.shared.subscribe()]
        try await Task.sleep(for: .milliseconds(3000))
        XCTAssertFalse(CPUMonitor.shared.history.isEmpty)
        XCTAssertGreaterThan(MemoryMonitor.shared.total, 0)
        XCTAssertFalse(DiskMonitor.shared.volumes.isEmpty)
        XCTAssertFalse(ProcessMonitor.shared.processes.isEmpty)
        print("[metrics] monitors: cpu", CPUMonitor.shared.usage, "P", CPUMonitor.shared.performanceCoreCount,
              "E", CPUMonitor.shared.efficiencyCoreCount, "disk read/s", DiskMonitor.shared.readRate,
              "top", ProcessMonitor.shared.top(3).map(\.name))
        subs.forEach { $0.cancel() }
        XCTAssertFalse(CPUMonitor.shared.isActive)
        XCTAssertTrue(ProcessMonitor.shared.processes.isEmpty, "process list is dropped when nobody watches")
    }
}
