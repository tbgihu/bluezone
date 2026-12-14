import Foundation

/// One fan the SMC lets Bluezone drive, with its keys and its own speed range in rpm.
public struct Fan: Equatable, Sendable {
    public let index: Int
    /// `F{i}Md`, or `F{i}md` on generations that spell it so: 0 macOS drives the fan, 1 `target` does.
    public let mode: SMCKey
    public let minimum: Double
    public let maximum: Double

    public init(index: Int, mode: SMCKey, minimum: Double, maximum: Double) {
        self.index = index
        self.mode = mode
        self.minimum = minimum
        self.maximum = maximum
    }

    public var actualKey: SMCKey { .fan(index, "Ac") }
    public var targetKey: SMCKey { .fan(index, "Tg") }

    /// A speed in rpm within the fan's own range.
    public func clamp(_ rpm: Double) -> Double { min(max(rpm, minimum), maximum) }
}

/// Where a temperature comes from: one key, or the hottest valid reading of several.
public enum TemperatureSource: Equatable, Sendable {
    case key(SMCKey)
    case hottest([SMCKey])

    /// Readings outside this range are not a temperature (power-gated sensors read -4, 0 or 5.2 °C).
    public static let plausible = 20.0...130.0

    public func read(_ smc: SMCAccess) -> Double? {
        switch self {
        case .key(let key):
            return smc.float(key)
        case .hottest(let keys):
            return keys.compactMap { smc.float($0) }.filter { Self.plausible.contains($0) }.max()
        }
    }

    public var description: String {
        switch self {
        case .key(let key): key.description
        case .hottest(let keys): "hottest of \(keys.count) die sensors"
        }
    }
}

/// What discovery found on this Mac: everything Bluezone reads and the fans it may drive. Nothing comes from a
/// per-model table.
public struct Machine: Equatable, Sendable {
    public var fans: [Fan]
    /// The control input: `TCMz`, the SMC's own maximum over every CPU, GPU and efficiency-core die sensor.
    public var control: TemperatureSource
    /// The SSD's temperature, for the SSD curve.
    public var ssd: TemperatureSource?
    /// For sniffler only: total system power (`PSTR`, W), the PMU die maximum (`TPDX`) and a nearly constant
    /// reference (`TVA0`), each when present.
    public var power: SMCKey?
    public var die: SMCKey?
    public var reference: SMCKey?

    public init(fans: [Fan], control: TemperatureSource, ssd: TemperatureSource? = nil, power: SMCKey? = nil,
                die: SMCKey? = nil, reference: SMCKey? = nil) {
        self.fans = fans
        self.control = control
        self.ssd = ssd
        self.power = power
        self.die = die
        self.reference = reference
    }
}

/// Finds the fans and sensors at run time. A Mac with no fan, or whose fans or sensors aren't what Bluezone can
/// drive safely, is unsupported, with the reason in words.
public enum Discovery {
    public enum Result: Equatable, Sendable {
        case supported(Machine)
        case unsupported(String)
    }

    public static func discover(_ smc: SMCAccess) -> Result {
        guard let count = smc.byte("FNum") else { return .unsupported("This Mac has no fan Bluezone can find.") }
        guard count > 0 else { return .unsupported("This Mac has no fan.") }
        guard count <= 4 else { return .unsupported("This Mac reports \(count) fans, more than Bluezone expects.") }
        var fans: [Fan] = []
        for index in 0..<Int(count) {
            let speeds = ["Ac", "Tg", "Mn", "Mx"].map { SMCKey.fan(index, $0) }
            guard speeds.allSatisfy({ smc.info($0).map(isFloat) == true }),
                  let minimum = smc.float(.fan(index, "Mn")), let maximum = smc.float(.fan(index, "Mx")),
                  minimum >= 0, minimum < maximum else {
                return .unsupported("Fan \(index + 1)’s speed keys aren’t what Bluezone can drive.")
            }
            guard let mode = smc.modeKey(index), let value = smc.byte(mode) else {
                return .unsupported("Fan \(index + 1) has no mode key Bluezone can set.")
            }
            // 0 is macOS's control and 1 a target's (a previous run of the controller). Anything else is a mode
            // the firmware holds, which only a test-mode unlock (`Ftst`) releases; Bluezone doesn't use one.
            guard value <= 1 else { return .unsupported("This Mac doesn’t let Bluezone control its fan.") }
            fans.append(Fan(index: index, mode: mode, minimum: minimum, maximum: maximum))
        }
        guard let control = controlSource(smc) else {
            return .unsupported("This Mac has no die temperature Bluezone can read.")
        }
        func float(_ key: SMCKey) -> SMCKey? { smc.float(key) != nil ? key : nil }
        return .supported(Machine(fans: fans, control: control, ssd: ssdSource(smc), power: float("PSTR"),
                                  die: float("TPDX"), reference: float("TVA0")))
    }

    /// `TCMz` where it exists; else the hottest of every CPU (`Tp`), GPU (`Tg`) and efficiency-core (`Te`) die
    /// sensor, which takes about 100 reads instead of one.
    static func controlSource(_ smc: SMCAccess) -> TemperatureSource? {
        if smc.float("TCMz").map(TemperatureSource.plausible.contains) == true { return .key("TCMz") }
        let dies = smc.allKeys().filter { key in
            let name = key.description
            return ["Tp", "Tg", "Te"].contains(String(name.prefix(2))) && smc.info(key).map(isFloat) == true
        }
        guard !dies.isEmpty, TemperatureSource.hottest(dies).read(smc) != nil else { return nil }
        return .hottest(dies)
    }

    /// `TH0x` (the hotter of the SSD's sensors) where it exists, else the hottest `TH0` sensor, else none.
    static func ssdSource(_ smc: SMCAccess) -> TemperatureSource? {
        if smc.float("TH0x") != nil { return .key("TH0x") }
        let sensors = smc.allKeys().filter { $0.description.hasPrefix("TH0") && smc.info($0).map(isFloat) == true }
        return sensors.isEmpty ? nil : .hottest(sensors)
    }

    private static func isFloat(_ info: SMCKeyInfo) -> Bool { info.type == SMCKeyInfo.float && info.size == 4 }
}

/// A fan's readings in one tick.
public struct FanReading: Equatable, Sendable {
    public var actual: Double?
    public var target: Double?
    public var mode: UInt8?

    public init(actual: Double?, target: Double?, mode: UInt8?) {
        self.actual = actual
        self.target = target
        self.mode = mode
    }
}

/// Taking a fan from macOS, commanding it, and handing it back. Every write goes through here.
///
/// Neither a write's result nor an immediate read-back is trusted: the SMC can accept a mode and apply it later (a
/// Mac16,10 on macOS 27 accepted mode 1, read 0 straight after, and read 1 later). So a fan Bluezone has asked for is
/// possibly Bluezone's until released, and a release writes mode 0 whatever the mode reads.
public struct FanControl {
    public let smc: SMCAccess
    /// Waits the given seconds between reads (a simulated second in the tests).
    public let wait: (Double) -> Void

    /// How long a mode written to the SMC may take to read back, seconds.
    public static let settle = 5.0

    public init(smc: SMCAccess, wait: @escaping (Double) -> Void) {
        self.smc = smc
        self.wait = wait
    }

    public func read(_ fan: Fan) -> FanReading {
        FanReading(actual: smc.float(fan.actualKey), target: smc.float(fan.targetKey), mode: smc.byte(fan.mode))
    }

    /// Asks for the fan: mode 1. The fan then follows its target, which still holds macOS's own, so there is no
    /// step in speed. Returns the SMC's result; the mode reads 1 only once the SMC has applied it.
    public func request(_ fan: Fan) -> UInt8 {
        smc.write(fan.mode, byte: 1)
    }

    /// Sets the fan's target, within its range. Returns the SMC's result.
    @discardableResult
    public func command(_ fan: Fan, _ rpm: Double) -> UInt8 {
        smc.write(fan.targetKey, float: fan.clamp(rpm))
    }

    /// The last release of a run, for a process that exits after it: released, then, after `settle` (a mode 1
    /// still on its way lands by then), released again. Returns whether the second settled.
    @discardableResult
    public func releaseLast(_ fans: [Fan]) -> Bool {
        release(fans)
        wait(Self.settle)
        return release(fans)
    }

    /// Hands every fan to macOS with whatever this Mac allows, for a process that exits or starts after it
    /// (`bluezoned release`, the controller's start): the discovered fans' `releaseLast`, or where discovery doesn't
    /// accept this Mac, the guard's release by `FNum` and the mode keys alone (`Guard.release`), `settle` apart. A Mac
    /// discovery turns down may still have a fan an earlier run left in mode 1. Returns whether every fan was
    /// verified at mode 0; `false` without an SMC.
    public static func handBack(_ smc: SMCAccess?, wait: @escaping (Double) -> Void) -> Bool {
        guard let smc else { return false }
        if case .supported(let machine) = Discovery.discover(smc) {
            return FanControl(smc: smc, wait: wait).releaseLast(machine.fans)
        }
        _ = Guard.release(smc, wait: wait)
        wait(settle)
        return Guard.release(smc, wait: wait)
    }

    /// Mode 0 written to each fan, without reading back: for a caller that reads back on its own time.
    public func releaseNow(_ fans: [Fan]) {
        for fan in fans { _ = smc.write(fan.mode, byte: 0) }
    }

    /// Hands the fans to macOS (`SMCAccess.release(modes:wait:)`): mode 0 whatever they read, until it stays 0.
    /// Returns whether it did. The target is left as it is: macOS sets its own once it drives the fan.
    @discardableResult
    public func release(_ fans: [Fan]) -> Bool {
        smc.release(modes: fans.map(\.mode), wait: wait)
    }
}
