import Foundation
import IOKit
import Observation

/// A device plugged into the Mac over USB (or through a Thunderbolt dock's USB side).
public struct ConnectedDevice: Identifiable, Equatable, Sendable {
    /// The registry entry id: stable while the device stays plugged in.
    public let id: UInt64
    public let name: String
    public let vendor: String?

    public init(id: UInt64, name: String, vendor: String?) {
        self.id = id; self.name = name; self.vendor = vendor
    }
}

/// USB devices plugged into the Mac, hubs left out. One registry walk every five heartbeats,
/// only while something shows the list.
@MainActor @Observable
public final class DeviceMonitor: Monitor {
    public static let shared = DeviceMonitor()
    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(5))

    public private(set) var devices: [ConnectedDevice] = []
    public private(set) var hasRead = false

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
    }

    private func refresh() async {
        let fresh = await MetricsQueue.run { USBDeviceReader.read() }
        if fresh != devices { devices = fresh }
        if !hasRead { hasRead = true }
    }
}

enum USBDeviceReader {
    static func read() -> [ConnectedDevice] {
        var result: [ConnectedDevice] = []
        IOKitUtil.forEachService(matching: "IOUSBHostDevice") { service in
            // Class 9 is a hub: plumbing, not a device anyone plugged in on purpose.
            if (IOKitUtil.property(service, "bDeviceClass") as? NSNumber)?.intValue == 9 { return }
            let product = IOKitUtil.property(service, "USB Product Name") as? String
                ?? IOKitUtil.property(service, "kUSBProductString") as? String
                ?? IOKitUtil.name(service)
            guard let name = product?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                  !name.localizedCaseInsensitiveContains("hub") else { return }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            let vendor = (IOKitUtil.property(service, "USB Vendor Name") as? String)
                ?? (IOKitUtil.property(service, "kUSBVendorString") as? String)
            result.append(ConnectedDevice(id: id, name: name, vendor: vendor?.trimmingCharacters(in: .whitespaces)))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
