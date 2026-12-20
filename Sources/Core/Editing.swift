import Foundation

/// Shaping a curve in the window. Every edit lands on a grid of `step` (°C and %) and returns a curve that `problem`
/// accepts: points stay 1 °C apart, never lower when hotter, and no steeper than `steepest`. No point goes below the
/// limit (`Curve.limit`). A point is moved as near to where it was dragged as those rules allow, never refused.
///
/// The grid is the window's, not a limit of the chain: points are stored and sent as Doubles, the controller
/// interpolates in Doubles and the fan's target is a 32-bit float. `step` is fine enough to tune by (half a degree,
/// and half a percent, about 25 rpm on a 4,900 rpm fan), and `fineStep` is finer than the control loop can tell
/// apart: its temperature is filtered and falls back only past a 4 °C hysteresis, and a fan holds its speed to some
/// tens of rpm. Every value is a whole number of tenths, so what the window shows is exactly what is applied.
extension Curve {
    /// A drag's and an arrow key's step.
    public static let step = 0.5
    /// With Option held.
    public static let fineStep = 0.1

    /// The curve with point `index` moved as near to (`temperature`, `percent`), on a grid of `step`, as the rules
    /// allow.
    public func moving(_ index: Int, to temperature: Double, _ percent: Double, step: Double = Curve.step) -> Curve {
        guard points.indices.contains(index) else { return self }
        let before = index > 0 ? points[index - 1] : nil
        let after = index < points.count - 1 ? points[index + 1] : nil
        let lowest = Self.tenths((before?.temperature ?? Self.temperatures.lowerBound - Self.spacing) + Self.spacing)
        let highest = Self.tenths((after?.temperature ?? Self.temperatures.upperBound + Self.spacing) - Self.spacing)
        var moved = self
        // A temperature too close to a steep neighbour leaves no percent within the slope: it stays where it was.
        for candidate in [min(max(Self.snap(temperature, step), lowest), highest), points[index].temperature] {
            guard let range = percents(at: candidate, between: before, and: after) else { continue }
            moved.points[index] = CurvePoint(candidate, Self.tenths(min(max(Self.snap(percent, step), range.lowerBound), range.upperBound)))
            return moved
        }
        return self
    }

    /// The curve with a point added on it at `temperature` (on a grid of `step`), and the new point's index; `nil`
    /// when it has `pointCount`'s most points or one is closer than `spacing`. The new point's percent is the
    /// curve's there to the nearest tenth, so the curve keeps its shape.
    public func adding(at temperature: Double, step: Double = Curve.step) -> (curve: Curve, index: Int)? {
        let temperature = min(max(Self.snap(temperature, step), Self.temperatures.lowerBound), Self.temperatures.upperBound)
        guard points.count < Self.pointCount.upperBound,
              !points.contains(where: { abs($0.temperature - temperature) < Self.spacing - Self.tolerance }) else { return nil }
        let index = points.firstIndex { $0.temperature > temperature } ?? points.count
        var added = self
        added.points.insert(CurvePoint(temperature, percent(at: temperature)), at: index)
        let point = added.points[index]
        added = added.moving(index, to: point.temperature, point.percent, step: Self.fineStep)
        return added.points[index].temperature == temperature && added.problem == nil ? (added, index) : nil
    }

    /// The curve without point `index`; `nil` when it has `pointCount`'s fewest points. The neighbours' slope lies
    /// between the two it replaces, so the curve stays valid.
    public func removing(_ index: Int) -> Curve? {
        guard points.count > Self.pointCount.lowerBound, points.indices.contains(index) else { return nil }
        var removed = self
        removed.points.remove(at: index)
        return removed
    }

    /// The percents a point at `temperature` may have between its neighbours: not below the one before or above the
    /// one after, no steeper than `steepest` to either, and not below the limit. `nil` when there are none.
    private func percents(at temperature: Double, between before: CurvePoint?, and after: CurvePoint?) -> ClosedRange<Double>? {
        var low = Self.least(at: temperature), high = 100.0
        if let before {
            low = max(low, before.percent)
            high = min(high, before.percent + Self.steepest * (temperature - before.temperature))
        }
        if let after {
            high = min(high, after.percent)
            low = max(low, after.percent - Self.steepest * (after.temperature - temperature))
        }
        return low <= high + Self.tolerance ? low...max(low, high) : nil
    }

    /// `value` to the nearest multiple of `step`, as a whole number of tenths.
    static func snap(_ value: Double, _ step: Double) -> Double { tenths((value / step).rounded() * step) }

    /// The Double nearest a whole number of tenths, so equal values are equal Doubles.
    static func tenths(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
