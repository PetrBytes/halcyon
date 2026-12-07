import CoreAudio
import Darwin
import Foundation

// Per-app volume without a kernel extension or virtual audio driver.
//
// macOS 14.2 added Core Audio process taps. For an app whose volume isn't 100%:
//  1. a tap captures the app's audio and mutes its normal output (`.mutedWhenTapped`),
//  2. a private aggregate device pairs the tap (input) with the real output device,
//  3. our IOProc copies the tapped audio to the output, scaled by the app's volume.
// Apps left at 100% are never touched, so they cost nothing. The trade-offs are a few
// milliseconds of extra latency for adjusted apps and the System Audio Recording
// permission prompt (the audio never leaves the Mac or gets stored).

/// State shared with the real-time IO thread. The main thread only writes `target`
/// (an aligned Float32 store, atomic on arm64 and x86_64); everything else is IO-thread only.
final class TapRenderState {
    let target: UnsafeMutablePointer<Float32>
    private var current: Float32

    init(gain: Float32) {
        target = .allocate(capacity: 1)
        target.initialize(to: gain)
        current = gain
    }

    deinit { target.deallocate() }

    func setGain(_ gain: Float32) { target.pointee = gain }

    /// Copies the tap's stereo mix to the output streams with a click-free gain ramp.
    /// Real-time safe: no locks, no allocation, no Objective-C.
    func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)

        // Find the left and right input channels, interleaved or not.
        var left: UnsafeMutablePointer<Float32>?
        var right: UnsafeMutablePointer<Float32>?
        var leftStride = 1, rightStride = 1
        var inFrames = Int.max
        var found = 0
        for buffer in ins where found < 2 {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let channels = Int(max(buffer.mNumberChannels, 1))
            inFrames = min(inFrames, Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels))
            var c = 0
            while c < channels && found < 2 {
                if found == 0 { left = data + c; leftStride = channels } else { right = data + c; rightStride = channels }
                found += 1
                c += 1
            }
        }
        if found == 1 { right = left; rightStride = leftStride }
        if found == 0 { inFrames = 0 }

        var totalOut = 0
        for buffer in outs { totalOut += Int(buffer.mNumberChannels) }

        let from = current
        let to = target.pointee
        var channelIndex = 0
        for buffer in outs {
            let channels = Int(max(buffer.mNumberChannels, 1))
            defer { channelIndex += channels }
            guard let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
            let n = min(frames, inFrames)
            let step = n > 0 ? (to - from) / Float32(n) : 0
            for c in 0..<channels {
                let dst = data + c
                let index = channelIndex + c
                var i = 0
                if let l = left, let r = right, index < 2 || totalOut == 1 {
                    var gain = from
                    if totalOut == 1 {
                        while i < n {
                            dst[i * channels] = Self.limit((l[i * leftStride] + r[i * rightStride]) * 0.5 * gain)
                            gain += step
                            i += 1
                        }
                    } else {
                        let src = index == 0 ? l : r
                        let stride = index == 0 ? leftStride : rightStride
                        while i < n {
                            dst[i * channels] = Self.limit(src[i * stride] * gain)
                            gain += step
                            i += 1
                        }
                    }
                }
                // Silence the rest: extra channels (surround outputs) and any frames we had no input for.
                while i < frames {
                    dst[i * channels] = 0
                    i += 1
                }
            }
        }
        current = to
    }

    /// Soft knee above 0.9 so boosted audio (up to 150%) rounds off instead of clipping hard.
    @inline(__always)
    private static func limit(_ x: Float32) -> Float32 {
        let a = abs(x)
        guard a > 0.9 else { return x }
        let shaped = 0.9 + 0.1 * tanhf((a - 0.9) / 0.1)
        return x < 0 ? -shaped : shaped
    }
}

/// The C callback Core Audio calls on its real-time thread.
private let tapIOProc: AudioDeviceIOProc = { _, _, input, _, output, _, clientData in
    guard let clientData else { return noErr }
    Unmanaged<TapRenderState>.fromOpaque(clientData).takeUnretainedValue().render(input, output)
    return noErr
}

/// One app's tap, its private aggregate device and the IOProc that plays it back.
@available(macOS 14.2, *)
final class AppVolumeTap {
    let processObjects: [AudioObjectID]
    let outputUID: String
    let state: TapRenderState
    private var tapID = AudioObjectID.unknownObject
    private var aggregateID = AudioObjectID.unknownObject
    private var procID: AudioDeviceIOProcID?

    init(processObjects: [AudioObjectID], gain: Float32, outputUID: String, name: String) throws {
        self.processObjects = processObjects
        self.outputUID = outputUID
        self.state = TapRenderState(gain: gain)

        let description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        description.uuid = UUID()
        description.name = "Halcyon: \(name)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID.unknownObject
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw MixerError.coreAudio("Creating the audio tap", status) }
        tapID = tap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Halcyon \(name)",
            kAudioAggregateDeviceUIDKey: OutputDevices.ownDevicePrefix + description.uuid.uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var device = AudioObjectID.unknownObject
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else {
            teardown()
            throw MixerError.coreAudio("Creating the playback device", status)
        }
        aggregateID = device

        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcID(device, tapIOProc, Unmanaged.passUnretained(state).toOpaque(), &proc)
        guard status == noErr, let proc else {
            teardown()
            throw MixerError.coreAudio("Starting playback", status)
        }
        procID = proc
        status = AudioDeviceStart(device, proc)
        guard status == noErr else {
            teardown()
            throw MixerError.coreAudio("Starting playback", status)
        }
    }

    /// Stops playback and removes the tap, which also unmutes the app's own output.
    func teardown() {
        if let procID, aggregateID.isKnown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID.isKnown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknownObject
        }
        if tapID.isKnown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknownObject
        }
    }

    deinit { teardown() }
}

/// What the mixer wants tapped right now.
struct TapRequest: Equatable {
    let key: String
    let name: String
    let processObjects: [AudioObjectID]
    let gain: Float32
}

/// Owns the taps. Creating a tap and an aggregate device can take tens of milliseconds,
/// so all of that happens on a private serial queue, never on the main thread.
@available(macOS 14.2, *)
final class TapEngine {
    private let queue = DispatchQueue(label: "Halcyon.mixer.taps", qos: .userInitiated)
    private var taps: [String: AppVolumeTap] = [:]
    /// Reports failures (on the main queue) so the panel can say what went wrong.
    var onError: ((String) -> Void)?

    func apply(_ requests: [TapRequest], outputUID: String?) {
        queue.async { [self] in
            let wanted = Dictionary(requests.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for (key, tap) in taps {
                let request = wanted[key]
                if request == nil || request?.processObjects != tap.processObjects || tap.outputUID != outputUID {
                    tap.teardown()
                    taps[key] = nil
                }
            }
            guard let outputUID else { return }
            for request in requests {
                if let tap = taps[request.key] {
                    tap.state.setGain(request.gain)
                    continue
                }
                do {
                    taps[request.key] = try AppVolumeTap(processObjects: request.processObjects, gain: request.gain,
                                                         outputUID: outputUID, name: request.name)
                } catch {
                    let message = "\(request.name): \(error)"
                    DispatchQueue.main.async { self.onError?(message) }
                }
            }
        }
    }

    /// Volume-only change: no tap is rebuilt.
    func setGain(_ gain: Float32, for key: String) {
        queue.async { [self] in taps[key]?.state.setGain(gain) }
    }

    /// Removes every tap (quit, or permission revoked). Blocks until done so apps are unmuted.
    func stopAll() {
        queue.sync {
            for tap in taps.values { tap.teardown() }
            taps.removeAll()
        }
    }
}

/// The System Audio Recording permission that process taps need.
public enum CapturePermission: Sendable {
    case authorized, denied, unknown
}

/// TCC has no public API for this permission's state, so this uses the same private calls
/// other open-source tap apps use, looked up at runtime. If they're missing, the state is
/// `.unknown` and macOS prompts by itself on first use.
enum AudioCapturePermission {
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    static func status() -> CapturePermission {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: PreflightFn.self)(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ completion: @escaping (Bool) -> Void) {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else {
            completion(true)
            return
        }
        unsafeBitCast(sym, to: RequestFn.self)(service, nil) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }
}
