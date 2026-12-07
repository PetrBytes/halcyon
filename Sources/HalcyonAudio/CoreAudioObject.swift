import CoreAudio
import Foundation

// Small, allocation-free helpers for Core Audio's property API, so the rest of the mixer
// reads like plain Swift instead of pointer plumbing.

extension AudioObjectPropertyAddress {
    static func global(_ selector: AudioObjectPropertySelector) -> Self {
        Self(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func output(_ selector: AudioObjectPropertySelector,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Self {
        Self(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: element)
    }
}

extension AudioObjectID {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    static let unknownObject = AudioObjectID(kAudioObjectUnknown)

    var isKnown: Bool { self != AudioObjectID(kAudioObjectUnknown) }

    func has(_ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        return AudioObjectHasProperty(self, &a)
    }

    func isSettable(_ address: AudioObjectPropertyAddress) -> Bool {
        var a = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(self, &a, &settable) == noErr && settable.boolValue
    }

    /// Reads a fixed-size value, or returns `fallback` if the property is missing.
    func get<T>(_ address: AudioObjectPropertyAddress, _ fallback: T) -> T {
        var a = address
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        return status == noErr ? value : fallback
    }

    @discardableResult
    func set<T>(_ address: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var a = address
        var v = value
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectSetPropertyData(self, &a, 0, nil, size, $0) }
    }

    /// Reads an array of object IDs (devices, processes, streams).
    func objects(_ address: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var a = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var list = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(self, &a, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Reads a CFString property (names, UIDs, bundle IDs). The HAL hands these over retained.
    func string(_ address: AudioObjectPropertyAddress) -> String? {
        var a = address
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// Byte size of a property's data (0 if it is missing).
    func dataSize(_ address: AudioObjectPropertyAddress) -> UInt32 {
        var a = address
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr ? size : 0
    }
}

/// A Core Audio property listener that stays registered until `cancel()` or deinit.
/// Core Audio calls back on `queue`; the handler runs there.
final class PropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var registered = false

    init?(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
          queue: DispatchQueue = .main, handler: @escaping () -> Void) {
        self.object = object
        self.address = address
        self.queue = queue
        self.block = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(object, &self.address, queue, block) == noErr else { return nil }
        registered = true
    }

    func cancel() {
        guard registered else { return }
        registered = false
        AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
    }

    deinit { cancel() }
}

public enum MixerError: Error, CustomStringConvertible {
    case coreAudio(String, OSStatus)

    public var description: String {
        switch self {
        case let .coreAudio(step, status): return "\(step) failed (\(status))"
        }
    }
}
