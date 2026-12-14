import Foundation

/// A point of a fan curve: at `temperature` (°C) the fans run at `percent` of their own maximum speed. Stored as
/// `[temperature, percent]`.
public struct CurvePoint: Equatable, Sendable, Codable {
    public var temperature: Double
    public var percent: Double

    public init(_ temperature: Double, _ percent: Double) {
        self.temperature = temperature
        self.percent = percent
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        temperature = try container.decode(Double.self)
        percent = try container.decode(Double.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "a point is [temperature, percent]")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(temperature)
        try container.encode(percent)
    }
}

/// A fan curve: temperature to percent of each fan's maximum, linear between points and flat beyond the ends.
/// Percent of maximum, not rpm, so one curve fits any fan count and range. Stored as a list of points.
public struct Curve: Equatable, Sendable, Codable {
    public var points: [CurvePoint]

    public init(_ points: [CurvePoint]) { self.points = points }

    public init(from decoder: Decoder) throws { points = try [CurvePoint](from: decoder) }
    public func encode(to encoder: Encoder) throws { try points.encode(to: encoder) }

    public static let pointCount = 2...8
    public static let temperatures = 30.0...110.0
    /// Neighbouring points are at least this far apart, °C.
    public static let spacing = 1.0
    /// The steepest a curve may rise, percent per °C: 2.7 times the steepest built-in curve. From about 30 % per
    /// °C, the loop's own gain makes the fan hunt between speeds on a fast heatsink (DESIGN.md, "The control law").
    public static let steepest = 20.0
    /// Rounding's room in the checks below: 72.3 − 71.3 is 0.99999999999998 in Doubles, and still 1 °C apart.
    static let tolerance = 1e-9

    /// Why the curve can't be used, in words, or `nil` when it can. Hotter is never quieter: percents never fall.
    public var problem: String? {
        guard Self.pointCount.contains(points.count) else { return "A curve has 2 to 8 points." }
        for point in points {
            guard point.temperature.isFinite, point.percent.isFinite else { return "A curve’s points are numbers." }
            guard Self.temperatures.contains(point.temperature) else { return "A curve’s points are from 30 to 110 °C." }
            guard (0...100).contains(point.percent) else { return "A curve’s points are from 0 to 100 %." }
        }
        for (low, high) in zip(points, points.dropFirst()) {
            guard high.temperature - low.temperature >= Self.spacing - Self.tolerance else { return "A curve’s points are 1 °C apart or more." }
            guard high.percent >= low.percent else { return "A curve never runs the fan slower when it’s hotter." }
            guard (high.percent - low.percent) / (high.temperature - low.temperature) <= Self.steepest + Self.tolerance else {
                return "A curve rises by at most \(Int(Self.steepest)) % per °C."
            }
        }
        return nil
    }

    /// The percent at `temperature`.
    public func percent(at temperature: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 100 }
        if temperature <= first.temperature { return first.percent }
        if temperature >= last.temperature { return last.percent }
        let high = points.firstIndex { $0.temperature >= temperature }!
        let (a, b) = (points[high - 1], points[high])
        return a.percent + (b.percent - a.percent) * (temperature - a.temperature) / (b.temperature - a.temperature)
    }
}

/// The limit under every curve.
extension Curve {
    /// No curve runs a fan slower than this, whatever its points say: a hot chip always gets the fan, at full speed
    /// from 98 °C. It is Everyday's shape 5 °C warmer, and leaves a cool chip's fan as quiet as anyone wants it. Both
    /// presets lie above it. DESIGN.md, "The limit", has the argument for it and what it was checked on.
    public static let limit = Curve([.init(70, 20), .init(85, 37), .init(90, 53), .init(95, 78), .init(98, 100)])

    /// The percent the fans are run at at `temperature`: the curve's, or the limit's where that is higher.
    public func enforced(at temperature: Double) -> Double { max(percent(at: temperature), Self.limit.percent(at: temperature)) }

    /// The curve as it is enforced, corner by corner, for drawing: itself when it lies above the limit.
    public var enforced: Curve {
        func above(_ temperature: Double) -> Double { percent(at: temperature) - Self.limit.percent(at: temperature) }
        let corners = Set((points + Self.limit.points).map(\.temperature)).sorted()
        guard corners.contains(where: { above($0) < 0 }) else { return self }
        // Between two corners both are straight, so they cross once at most.
        let crossings = zip(corners, corners.dropFirst()).compactMap { low, high in
            above(low) * above(high) < 0 ? low + (high - low) * above(low) / (above(low) - above(high)) : nil
        }
        return Curve((corners + crossings).sorted().map { CurvePoint($0, enforced(at: $0)) })
    }

    /// The curve with each point under the limit lifted onto it. It stays valid: the limit never falls either, and is
    /// less steep than a curve may be.
    public var lifted: Curve { Curve(points.map { CurvePoint($0.temperature, max($0.percent, Self.least(at: $0.temperature))) }) }

    /// The lowest percent a point at `temperature` may have: the limit's, up to a whole tenth.
    static func least(at temperature: Double) -> Double { (limit.percent(at: temperature) * 10 - 1e-6).rounded(.up) / 10 }
}
