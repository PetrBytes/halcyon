import AudioToolbox
import CoreAudio
import Foundation

/// An output device as the mixer shows it.
public struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transport: UInt32

    /// SF Symbol for the device's kind.
    public var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "tv"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire:
            return n.contains("head") ? "headphones" : "hifispeaker"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            return "waveform"
        default:
            return n.contains("headphone") ? "headphones" : "speaker.wave.2"
        }
    }
}

/// Output devices, the default output, and its volume.
enum OutputDevices {
    /// UID prefix of the private aggregate devices the mixer creates. They are hidden from lists.
    static let ownDevicePrefix = "com.petrbytes.halcyon.tap."

    static func all() -> [AudioOutputDevice] {
        AudioObjectID.systemObject.objects(.global(kAudioHardwarePropertyDevices)).compactMap { id in
            guard id.dataSize(.output(kAudioDevicePropertyStreams)) > 0,
                  let uid = id.string(.global(kAudioDevicePropertyDeviceUID)),
                  !uid.hasPrefix(ownDevicePrefix),
                  !uid.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            let name = id.string(.global(kAudioObjectPropertyName)) ?? "Output"
            let transport = id.get(.global(kAudioDevicePropertyTransportType), UInt32(0))
            return AudioOutputDevice(id: id, uid: uid, name: name, transport: transport)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static var defaultOutput: AudioDeviceID {
        AudioObjectID.systemObject.get(.global(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(kAudioObjectUnknown))
    }

    @discardableResult
    static func setDefaultOutput(_ id: AudioDeviceID) -> Bool {
        AudioObjectID.systemObject.set(.global(kAudioHardwarePropertyDefaultOutputDevice), id) == noErr
    }

    static func uid(of id: AudioDeviceID) -> String? {
        id.string(.global(kAudioDevicePropertyDeviceUID))
    }

    // MARK: Volume

    private static let virtualMain = AudioObjectPropertyAddress.output(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    private static let mainScalar = AudioObjectPropertyAddress.output(kAudioDevicePropertyVolumeScalar)
    private static let mute = AudioObjectPropertyAddress.output(kAudioDevicePropertyMute)

    /// Addresses worth listening to for volume and mute changes on a device.
    static func volumeAddresses(for id: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        [virtualMain, mainScalar, mute].filter { id.has($0) }
    }

    /// 0...1, or nil if the device has no software volume (e.g. some HDMI outputs).
    static func volume(of id: AudioDeviceID) -> Float? {
        if id.has(virtualMain) { return id.get(virtualMain, Float32(0)) }
        if id.has(mainScalar) { return id.get(mainScalar, Float32(0)) }
        return nil
    }

    static func canSetVolume(of id: AudioDeviceID) -> Bool {
        id.isSettable(virtualMain) || id.isSettable(mainScalar)
    }

    static func setVolume(_ value: Float, of id: AudioDeviceID) {
        let v = Float32(min(max(value, 0), 1))
        if id.isSettable(virtualMain) {
            id.set(virtualMain, v)
        } else if id.isSettable(mainScalar) {
            id.set(mainScalar, v)
        }
        // Moving the slider up from zero should also unmute, like the system volume keys.
        if v > 0, isMuted(id) == true { setMuted(false, id) }
    }

    static func isMuted(_ id: AudioDeviceID) -> Bool? {
        id.has(mute) ? id.get(mute, UInt32(0)) != 0 : nil
    }

    static func setMuted(_ muted: Bool, _ id: AudioDeviceID) {
        if id.isSettable(mute) { id.set(mute, UInt32(muted ? 1 : 0)) }
    }
}
