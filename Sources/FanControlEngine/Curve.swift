import Foundation

/// One point on a temperature -> fan speed curve.
/// `percent` is 0...100 of the fan's usable range (0 = the fan's minimum RPM, 100 = its maximum).
/// Using a percentage instead of raw RPM means one curve works for fans with different limits.
public struct CurvePoint: Codable, Hashable, Sendable {
    public var temperature: Double   // degrees Celsius
    public var percent: Double       // 0...100

    public init(temperature: Double, percent: Double) {
        self.temperature = temperature
        self.percent = percent
    }
}

/// How several sensors are combined into the single temperature a curve looks at.
public enum MixFunction: String, Codable, CaseIterable, Identifiable, Sendable {
    case max, average, min

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .max: return "Hottest (max)"
        case .average: return "Average"
        case .min: return "Coolest (min)"
        }
    }

    /// Returns nil when there are no readings, so callers can fall back to a safe mode.
    public func combine(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        switch self {
        case .max: return values.max()
        case .min: return values.min()
        case .average: return values.reduce(0, +) / Double(values.count)
        }
    }
}

/// A named curve that reads one or more sensors and outputs a fan speed percentage.
/// Several fans can share the same curve.
public struct FanCurve: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Kept sorted by temperature. Use `setPoints` or `normalize()` after editing.
    public var points: [CurvePoint]
    /// IDs of the sensors this curve reads (see `Sensor.id`).
    public var sensorIDs: [String]
    public var mix: MixFunction
    /// Degrees Celsius. The fan speeds up immediately when it gets hotter, but only slows down
    /// once the temperature has dropped this far below the last value it reacted to.
    /// Stops fans from "hunting" up and down when the temperature wobbles.
    public var hysteresis: Double
    /// Seconds. How long the fan takes to get most of the way to a new speed (a time constant).
    /// 0 means react instantly.
    public var responseTime: Double

    public init(
        id: UUID = UUID(),
        name: String,
        points: [CurvePoint],
        sensorIDs: [String] = [],
        mix: MixFunction = .max,
        hysteresis: Double = 2,
        responseTime: Double = 3
    ) {
        self.id = id
        self.name = name
        self.points = []
        self.sensorIDs = sensorIDs
        self.mix = mix
        self.hysteresis = hysteresis
        self.responseTime = responseTime
        setPoints(points)
    }

    public mutating func setPoints(_ newPoints: [CurvePoint]) {
        points = newPoints
        normalize()
    }

    /// Clamps every point into range and sorts by temperature.
    public mutating func normalize() {
        points = points
            .map { CurvePoint(temperature: $0.temperature.clamped(to: FanCurve.temperatureRange),
                              percent: $0.percent.clamped(to: 0...100)) }
            .sorted { $0.temperature < $1.temperature }
    }

    public static let temperatureRange: ClosedRange<Double> = 0...110

    /// Linear interpolation between points. Below the first point uses the first point's speed,
    /// above the last point uses the last point's speed.
    public func percent(at temperature: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 100 }
        if temperature <= first.temperature { return first.percent }
        if temperature >= last.temperature { return last.percent }
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if temperature <= b.temperature {
                let span = b.temperature - a.temperature
                if span <= 0 { return b.percent }
                let t = (temperature - a.temperature) / span
                return a.percent + t * (b.percent - a.percent)
            }
        }
        return last.percent
    }

    /// A sensible starting curve: quiet until 50 °C, full speed at 90 °C.
    public static func defaultCurve(name: String = "Default", sensorIDs: [String] = []) -> FanCurve {
        FanCurve(name: name,
                 points: [
                    CurvePoint(temperature: 40, percent: 0),
                    CurvePoint(temperature: 55, percent: 15),
                    CurvePoint(temperature: 70, percent: 45),
                    CurvePoint(temperature: 85, percent: 85),
                    CurvePoint(temperature: 92, percent: 100),
                 ],
                 sensorIDs: sensorIDs)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
