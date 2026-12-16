import Foundation

/// The facts the controller needs about one fan, independent of how the hardware layer models it.
public struct FanInput: Hashable, Sendable {
    public var key: String
    public var minRPM: Double
    public var maxRPM: Double

    public init(key: String, minRPM: Double, maxRPM: Double) {
        self.key = key
        self.minRPM = minRPM
        self.maxRPM = maxRPM
    }

    public func rpm(forPercent percent: Double) -> Double {
        let p = percent.clamped(to: 0...100)
        return minRPM + (maxRPM - minRPM) * p / 100
    }
}

/// What the controller wants done with one fan this tick.
public enum FanCommand: Hashable, Sendable {
    case auto(fanKey: String)
    case target(fanKey: String, rpm: Double, percent: Double)

    public var fanKey: String {
        switch self {
        case .auto(let k): return k
        case .target(let k, _, _): return k
        }
    }
}

/// The control loop's brain. Pure logic with no hardware or UI, so it can be unit tested.
///
/// Call `tick` once per update with the latest sensor readings. It returns one command per fan.
/// It remembers state between ticks (for hysteresis and smoothing), so keep one instance alive.
public final class CurveController {
    /// Per-curve memory.
    struct CurveState {
        var reactedTemperature: Double   // temperature the hysteresis logic last accepted
        var outputPercent: Double        // smoothed output
    }

    private var curveStates: [UUID: CurveState] = [:]
    private var lastTick: Date?

    /// The temperature each curve is currently responding to (after mixing + hysteresis). For the UI.
    public private(set) var curveTemperatures: [UUID: Double] = [:]
    /// The smoothed output of each curve. For the UI.
    public private(set) var curveOutputs: [UUID: Double] = [:]
    /// True while the emergency override is active.
    public private(set) var emergencyActive = false

    /// Once on, the emergency override stays on until every trusted sensor is this many
    /// degrees below the emergency temperature, so fans don't flap around the threshold.
    public static let emergencyClearMargin = 5.0

    /// Curve outputs below this count as 0 % (smoothing only approaches 0 asymptotically).
    public static let fanOffBelowPercent = 0.5

    public init() {}

    /// Forget all memory, e.g. after switching profiles.
    public func reset() {
        curveStates.removeAll()
        curveTemperatures.removeAll()
        curveOutputs.removeAll()
        lastTick = nil
        emergencyActive = false
    }

    public func tick(profile: Profile,
                     readings: [String: Double],
                     fans: [FanInput],
                     emergencySensorIDs: Set<String>? = nil,
                     now: Date = Date()) -> [FanCommand] {
        let dt = lastTick.map { now.timeIntervalSince($0) } ?? 0
        lastTick = now

        // Only trusted sensors may trigger the emergency override (nil = all of them).
        let threshold = emergencyActive ? profile.emergencyTemperature - Self.emergencyClearMargin
                                        : profile.emergencyTemperature
        emergencyActive = readings.contains { id, celsius in
            celsius >= threshold && (emergencySensorIDs?.contains(id) ?? true)
        }

        // Evaluate each curve once, even if several fans use it.
        var outputs: [UUID: Double] = [:]
        for curve in profile.curves {
            let values = curve.sensorIDs.compactMap { readings[$0] }
            guard let mixed = curve.mix.combine(values) else {
                // No usable sensor: leave it out; fans on this curve fall back to Auto.
                curveStates[curve.id] = nil
                curveTemperatures[curve.id] = nil
                curveOutputs[curve.id] = nil
                continue
            }
            let isNew = curveStates[curve.id] == nil
            var state = curveStates[curve.id]
                ?? CurveState(reactedTemperature: mixed, outputPercent: curve.percent(at: mixed))

            // Hysteresis: rise immediately, fall only after dropping `hysteresis` degrees.
            if mixed > state.reactedTemperature || mixed <= state.reactedTemperature - curve.hysteresis {
                state.reactedTemperature = mixed
            }
            let target = curve.percent(at: state.reactedTemperature)

            // Smoothing: exponential approach with time constant `responseTime`.
            if isNew || curve.responseTime <= 0 {
                state.outputPercent = target
            } else if dt > 0 {
                let alpha = 1 - exp(-dt / curve.responseTime)
                state.outputPercent += (target - state.outputPercent) * alpha
            }

            curveStates[curve.id] = state
            curveTemperatures[curve.id] = state.reactedTemperature
            curveOutputs[curve.id] = state.outputPercent
            outputs[curve.id] = state.outputPercent
        }
        // Drop memory of curves that were deleted.
        let live = Set(profile.curves.map(\.id))
        curveStates = curveStates.filter { live.contains($0.key) }

        return fans.map { fan in
            let setting = profile.setting(for: fan.key)
            if emergencyActive && setting.mode != .auto {
                return .target(fanKey: fan.key, rpm: fan.maxRPM, percent: 100)
            }
            switch setting.mode {
            case .auto:
                return .auto(fanKey: fan.key)
            case .fixed:
                return .target(fanKey: fan.key, rpm: fan.rpm(forPercent: setting.fixedPercent),
                               percent: setting.fixedPercent)
            case .curve:
                guard let id = setting.curveID, let percent = outputs[id] else {
                    return .auto(fanKey: fan.key)   // missing curve or sensors: fail safe
                }
                // 0 % means "off". The SMC won't hold a manual target below the fan's
                // minimum, so hand the fan back to macOS, which stops it while the Mac
                // is cool (and still spins it up by itself if it gets hot). To keep a
                // fan at its minimum speed instead, use 1 % as the lowest curve point.
                if percent < Self.fanOffBelowPercent { return .auto(fanKey: fan.key) }
                return .target(fanKey: fan.key, rpm: fan.rpm(forPercent: percent), percent: percent)
            }
        }
    }
}
