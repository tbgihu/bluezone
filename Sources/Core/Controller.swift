import Foundation

/// Exponential smoothing with time constant `tau` seconds, for samples `dt` seconds apart.
public struct Smoothing: Sendable {
    public let tau: Double
    public private(set) var value: Double?

    public init(tau: Double) { self.tau = tau }

    public mutating func add(_ sample: Double, dt: Double) {
        value = value.map { $0 + (1 - exp(-dt / tau)) * (sample - $0) } ?? sample
    }
}

/// The control temperature as the curve sees it: plausible readings only, the median of the last three (the die
/// maximum jumps by up to 14 °C for a single sample), then smoothed over 2 s.
public struct TemperatureFilter: Sendable {
    private var window: [Double] = []
    private var smoothing = Smoothing(tau: 2)

    public init() {}

    public var value: Double? { smoothing.value }

    /// Adds a reading; returns whether it was plausible. An implausible one changes nothing.
    @discardableResult
    public mutating func add(_ raw: Double?, dt: Double) -> Bool {
        guard let raw, raw.isFinite, TemperatureSource.plausible.contains(raw) else { return false }
        window.append(raw)
        if window.count > 3 { window.removeFirst() }
        smoothing.add(window.sorted()[window.count / 2], dt: dt)
        return true
    }
}

/// The control law: a monotone curve on the filtered temperature, never below the limit (`Curve.limit`), with
/// hysteresis on the way down and slew limits in both directions. It has no integrator, so a fan saturated at 100 %
/// has nothing to wind up: above the curve's last point the command is the fan's maximum and stays there, quietly.
public struct Controller: Sendable {
    // The tuning (DESIGN.md, "Defaults"). Never saved, so an update that improves it reaches every Mac.
    /// °C the temperature must fall below the one that set the speed before the speed follows it down.
    static let hysteresis = 4.0
    /// Percent of each fan's maximum per second.
    static let rampUp = 16.0
    static let rampDown = 0.8
    /// On the SSD's temperature. A cool SSD asks for no more than the limit's least.
    static let ssdCurve = Curve([.init(49, 20), .init(50, 27), .init(60, 100)])

    public var curve: Curve
    public let fans: [Fan]
    /// The temperature the curve is read at: the filtered temperature on the way up, at most `hysteresis` above
    /// it on the way down.
    public private(set) var effective: Double?
    /// Each fan's command, rpm, on its way to `wants` at the ramp rates.
    public private(set) var commands: [Double]
    /// Each fan's speed the curve asks for now, rpm.
    public private(set) var wants: [Double]

    /// Starts from each fan's current speed, so taking over never steps the speed.
    public init(curve: Curve, fans: [Fan], start: [Double]) {
        self.curve = curve
        self.fans = fans
        commands = zip(fans, start).map { $0.clamp($1) }
        wants = commands
    }

    /// One tick: the new command for each fan, `dt` seconds after the last.
    public mutating func step(temperature: Double, ssd: Double?, dt: Double) -> [Double] {
        let h = Self.hysteresis
        if let current = effective, temperature <= current {
            if temperature < current - h { effective = temperature + h }
        } else {
            effective = temperature
        }
        var percent = curve.enforced(at: effective!)
        if let ssd { percent = max(percent, Self.ssdCurve.percent(at: ssd)) }
        for (index, fan) in fans.enumerated() {
            let want = fan.clamp(percent / 100 * fan.maximum)
            wants[index] = want
            let command = commands[index]
            commands[index] = command < want
                ? min(want, command + Self.rampUp / 100 * fan.maximum * dt)
                : max(want, command - Self.rampDown / 100 * fan.maximum * dt)
        }
        return commands
    }
}
