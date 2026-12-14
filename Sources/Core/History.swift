import Foundation

/// One minute of the control loop's own readings, as sniffler keeps them: `history/minutes-YYYY-MM.bin`, 32 bytes
/// each, little-endian, appended once a minute and kept 13 months. A value that wasn't read is stored as 0 and
/// read back as `nil`.
///
/// | Offset | Type | Field |
/// |---|---|---|
/// | 0 | u32 | minute since 1970, UTC |
/// | 4, 6 | u16 | control temperature mean and maximum, 0.01 °C (filtered) |
/// | 8 | u16 | SSD temperature mean, 0.01 °C |
/// | 10 | u16 | reference temperature (`TVA0`) mean, 0.01 °C |
/// | 12 | u16 | system power (`PSTR`) mean, 0.01 W |
/// | 14, 16 | u16 | fan 0 actual and target mean, rpm (the target is macOS's own while it drives the fan) |
/// | 18 | u16 | fan 0 actual standard deviation within the minute, 0.1 rpm |
/// | 20, 22 | u16 | fan 1 actual and target mean, rpm |
/// | 24 | u16 | PMU die maximum (`TPDX`) mean, 0.01 °C |
/// | 26 | u8 | state: 0 macOS (Off), 1 Bluezone (or its fan check), 2 macOS after a fault, 3 asleep or stopping |
/// | 27 | u8 | plausible control temperature readings |
/// | 28 | u8 | times the raw control temperature changed (0: it didn't move) |
/// | 29 | u8 | highest thermal pressure level (0 nominal) |
/// | 30 | u8 | `Flags` |
/// | 31 | u8 | `CurveID` |
public struct MinuteRecord: Equatable, Sendable {
    public var minute: UInt32
    public var temperature: Double?
    public var temperatureMax: Double?
    public var ssd: Double?
    public var reference: Double?
    public var power: Double?
    public var fanActual: Double?
    public var fanTarget: Double?
    public var fanJitter: Double?
    public var fan1Actual: Double?
    public var fan1Target: Double?
    public var die: Double?
    public var state: UInt8 = 0
    public var valid: UInt8 = 0
    public var changes: UInt8 = 0
    public var pressure: UInt8 = 0
    public var flags: Flags = []
    public var curve: UInt8 = 0

    public init(minute: UInt32) { self.minute = minute }

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// The controller started, or the Mac woke, in this minute.
        public static let start = Flags(rawValue: 1)
        /// The preset or curve changed.
        public static let config = Flags(rawValue: 2)
        /// Fan 0's target was at its maximum.
        public static let maximum = Flags(rawValue: 4)
        /// Fan 0's target moved by 20 rpm or more.
        public static let targetMoved = Flags(rawValue: 8)
    }

    public static let size = 32

    public var bytes: [UInt8] {
        var out = Bytes()
        out.u32(minute)
        out.u16(temperature, 100); out.u16(temperatureMax, 100); out.u16(ssd, 100); out.u16(reference, 100)
        out.u16(power, 100); out.u16(fanActual, 1); out.u16(fanTarget, 1); out.u16(fanJitter, 10)
        out.u16(fan1Actual, 1); out.u16(fan1Target, 1); out.u16(die, 100)
        out.data += [state, valid, changes, pressure, flags.rawValue, curve]
        return out.data
    }

    public init?(_ bytes: some Collection<UInt8>) {
        guard bytes.count == Self.size else { return nil }
        var input = Reader(Array(bytes))
        minute = input.u32()
        guard minute > 0 else { return nil }
        temperature = input.u16(100); temperatureMax = input.u16(100); ssd = input.u16(100); reference = input.u16(100)
        power = input.u16(100); fanActual = input.u16(1); fanTarget = input.u16(1); fanJitter = input.u16(10)
        fan1Actual = input.u16(1); fan1Target = input.u16(1); die = input.u16(100)
        state = input.u8(); valid = input.u8(); changes = input.u8(); pressure = input.u8()
        flags = Flags(rawValue: input.u8()); curve = input.u8()
    }

    /// Thermal resistance as sniffler measures it: control temperature per watt, °C/W.
    public var resistance: Double? {
        guard let temperature, let power, power >= 1 else { return nil }
        return temperature / power
    }
}

/// Which curve set the fans' speed: 0 macOS, 1 and 2 the built-in curves, 3 to 255 a custom curve (a hash of its
/// points), so comparisons of fan speed stay within one curve.
public enum CurveID {
    /// The id of the configuration's curve, while Bluezone drives the fans by it.
    public static func of(_ config: Config, state: SupervisorState) -> UInt8 {
        guard state == .controlling, let curve = config.curve else { return 0 }
        return of(config.preset, curve: curve)
    }

    private static func of(_ preset: Preset, curve: Curve) -> UInt8 {
        switch preset {
        case .sustained: return 1
        case .everyday: return 2
        case .off, .custom: break
        }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325                     // FNV-1a over the points, in tenths
        for value in curve.points.flatMap({ [$0.temperature, $0.percent] }) {
            hash = (hash ^ UInt64(bitPattern: Int64((value * 10).rounded()))) &* 0x100_0000_01b3
        }
        return UInt8(3 + hash % 253)
    }
}

/// Adds up the ticks of the minute under way into a `MinuteRecord`.
public struct MinuteAccumulator: Sendable {
    private var record: MinuteRecord?
    private var count = 0
    private var sums: [Double] = Array(repeating: 0, count: 10)
    private var counts: [Int] = Array(repeating: 0, count: 10)
    private var fanSquares = 0.0
    private var targetRange: (Double, Double)?
    private var lastRaw: Double?
    private var pending: MinuteRecord.Flags = []

    public init() {}

    /// Marks the minute under way (or the next one) with a flag.
    public mutating func mark(_ flag: MinuteRecord.Flags) { pending.insert(flag) }

    /// Adds a tick. Returns the previous minute's record when the tick starts a new minute.
    public mutating func add(_ tick: Tick, pressure: UInt8, curve: UInt8, fanMaximum: Double?) -> MinuteRecord? {
        let minute = UInt32(max(tick.time.timeIntervalSince1970, 60) / 60)
        var finished: MinuteRecord?
        if let current = record, current.minute != minute {
            finished = finish()
        }
        if record == nil {
            record = MinuteRecord(minute: minute)
            count = 0
            sums = sums.map { _ in 0 }
            counts = counts.map { _ in 0 }
            fanSquares = 0
            targetRange = nil
        }
        record!.flags.formUnion(pending)
        pending = []
        count += 1
        if let raw = tick.raw, TemperatureSource.plausible.contains(raw) {
            record!.valid = record!.valid &+ 1
            if let lastRaw, raw != lastRaw { record!.changes = min(record!.changes, 254) + 1 }
        }
        lastRaw = tick.raw
        let values: [Double?] = [tick.temperature, tick.ssd, tick.reference, tick.power, tick.fans.first?.actual,
                                 tick.fans.first?.target, tick.fans.dropFirst().first?.actual,
                                 tick.fans.dropFirst().first?.target, tick.die]
        for (index, value) in values.enumerated() {
            guard let value, value.isFinite else { continue }
            sums[index] += value
            counts[index] += 1
        }
        if let temperature = tick.temperature { record!.temperatureMax = max(record!.temperatureMax ?? 0, temperature) }
        if let actual = tick.fans.first?.actual { fanSquares += actual * actual }
        if let target = tick.fans.first?.target {
            targetRange = targetRange.map { (min($0.0, target), max($0.1, target)) } ?? (target, target)
            if let fanMaximum, target >= fanMaximum - 1 { record!.flags.insert(.maximum) }
        }
        record!.pressure = max(record!.pressure, pressure)
        record!.curve = curve
        record!.state = switch tick.state {
        case .off: 0
        case .checking, .acquiring, .controlling: 1
        case .held: 2
        case .asleep, .stopped: 3
        }
        return finished
    }

    /// Ends the minute under way and returns its record.
    public mutating func finish() -> MinuteRecord? {
        guard var done = record else { return nil }
        record = nil
        func mean(_ index: Int) -> Double? { counts[index] > 0 ? sums[index] / Double(counts[index]) : nil }
        done.temperature = mean(0)
        done.ssd = mean(1)
        done.reference = mean(2)
        done.power = mean(3)
        done.fanActual = mean(4)
        done.fanTarget = mean(5)
        done.fan1Actual = mean(6)
        done.fan1Target = mean(7)
        done.die = mean(8)
        if let fanMean = done.fanActual {
            done.fanJitter = sqrt(max(fanSquares / Double(counts[4]) - fanMean * fanMean, 0))
        }
        if let (low, high) = targetRange, high - low >= Supervisor.writeStep { done.flags.insert(.targetMoved) }
        return done
    }
}

/// One day's steady minutes in one operating condition: `history/days.bin`, 40 bytes each, kept for good. A
/// condition is a fan speed bin (250 rpm), a power bin (5 W) and the curve in use. A record is kept for a condition
/// with at least 60 steady minutes in the day, or any minute under thermal pressure.
///
/// | Offset | Type | Field |
/// |---|---|---|
/// | 0 | u16 | day since 2020-01-01, UTC |
/// | 2, 3, 4 | u8 | fan speed bin, power bin, `CurveID` |
/// | 6 | u16 | steady minutes |
/// | 8 | f32 | control temperature mean, °C |
/// | 12 | f32 | power mean, W |
/// | 16 | f32 | fan 0 actual mean, rpm |
/// | 20 | f32 | tracking error mean, (target - actual) / target, in minutes whose target held still (NaN: none) |
/// | 24 | f32 | fan 0 jitter mean, rpm (NaN: none) |
/// | 28 | f32 | control temperature minus `TPDX`, °C (NaN: none) |
/// | 32 | f32 | SSD temperature minus `TPDX`, °C (NaN: none) |
/// | 36 | u16 | minutes under thermal pressure, steady or not |
/// | 38 | u16 | minutes, steady or not |
public struct DayRecord: Equatable, Sendable {
    public var day: UInt16
    public var rpmBin: UInt8
    public var powerBin: UInt8
    public var curve: UInt8
    public var steady: UInt16 = 0
    public var temperature: Float = .nan
    public var power: Float = .nan
    public var fan: Float = .nan
    public var tracking: Float = .nan
    public var jitter: Float = .nan
    public var dieOffset: Float = .nan
    public var ssdOffset: Float = .nan
    public var pressure: UInt16 = 0
    public var minutes: UInt16 = 0

    public init(day: UInt16, rpmBin: UInt8, powerBin: UInt8, curve: UInt8) {
        self.day = day
        self.rpmBin = rpmBin
        self.powerBin = powerBin
        self.curve = curve
    }

    public static let size = 40
    public static let rpmBinWidth = 250.0
    public static let powerBinWidth = 5.0
    /// Steady minutes a day needs in a condition before its values count.
    public static let enough: UInt16 = 60

    /// Days since 2020-01-01 for a minute since 1970.
    public static func day(ofMinute minute: UInt32) -> Int { Int(minute / 1440) - 18262 }

    /// °C/W, as `MinuteRecord.resistance`.
    public var resistance: Double { Double(temperature / power) }
    /// The middle of the power bin, W.
    public var binPower: Double { (Double(powerBin) + 0.5) * Self.powerBinWidth }

    public static func ==(a: DayRecord, b: DayRecord) -> Bool { a.bytes == b.bytes }

    public var bytes: [UInt8] {
        var out = Bytes()
        out.u16(day)
        out.data += [rpmBin, powerBin, curve, 0]
        out.u16(steady)
        for value in [temperature, power, fan, tracking, jitter, dieOffset, ssdOffset] { out.f32(value) }
        out.u16(pressure)
        out.u16(minutes)
        return out.data
    }

    public init?(_ bytes: some Collection<UInt8>) {
        guard bytes.count == Self.size else { return nil }
        var input = Reader(Array(bytes))
        day = input.u16raw()
        rpmBin = input.u8(); powerBin = input.u8(); curve = input.u8(); _ = input.u8()
        steady = input.u16raw()
        temperature = input.f32(); power = input.f32(); fan = input.f32(); tracking = input.f32()
        jitter = input.f32(); dieOffset = input.f32(); ssdOffset = input.f32()
        pressure = input.u16raw()
        minutes = input.u16raw()
    }
}

/// Turns a day's minute records into its `DayRecord`s.
public enum DayAggregator {
    /// The trailing minutes a steady minute looks back over, itself included.
    public static let window = 10

    /// The records of `day` (since 2020-01-01). `minutes` holds that day's records and the 9 before it, in any
    /// order; a minute is steady when the 10 minutes ending with it are all recorded, none of them started the
    /// controller or changed the configuration, it has 55 or more plausible readings, and over those 10 minutes
    /// the control temperature moved at most 2 °C, fan 0 at most 150 rpm and the power at most 15 % of its mean.
    public static func aggregate(day: Int, minutes: [MinuteRecord]) -> [DayRecord] {
        let byMinute = Dictionary(minutes.map { ($0.minute, $0) }, uniquingKeysWith: { a, _ in a })
        struct Key: Hashable { let rpm: UInt8, power: UInt8, curve: UInt8 }
        struct Sums {
            var steady = 0, minutes = 0, pressure = 0
            var temperature = 0.0, power = 0.0, fan = 0.0
            var tracking = (0.0, 0), jitter = (0.0, 0), die = (0.0, 0), ssd = (0.0, 0)
        }
        var bins: [Key: Sums] = [:]
        for record in minutes where DayRecord.day(ofMinute: record.minute) == day {
            guard record.state != 3, let fan = record.fanActual, let power = record.power, power > 0 else { continue }
            let key = Key(rpm: UInt8(min(fan / DayRecord.rpmBinWidth, 255)), power: UInt8(min(power / DayRecord.powerBinWidth, 255)),
                          curve: record.curve)
            var sums = bins[key] ?? Sums()
            sums.minutes += 1
            if record.pressure > 0 { sums.pressure += 1 }
            if steady(record, in: byMinute), let temperature = record.temperature {
                sums.steady += 1
                sums.temperature += temperature
                sums.power += power
                sums.fan += fan
                if let target = record.fanTarget, target > 0, !record.flags.contains(.targetMoved) {
                    sums.tracking.0 += (target - fan) / target
                    sums.tracking.1 += 1
                }
                if let jitter = record.fanJitter { sums.jitter.0 += jitter; sums.jitter.1 += 1 }
                if let die = record.die {
                    sums.die.0 += temperature - die
                    sums.die.1 += 1
                    if let ssd = record.ssd { sums.ssd.0 += ssd - die; sums.ssd.1 += 1 }
                }
            }
            bins[key] = sums
        }
        func mean(_ sum: (Double, Int)) -> Float { sum.1 > 0 ? Float(sum.0 / Double(sum.1)) : .nan }
        return bins.compactMap { key, sums -> DayRecord? in
            guard sums.steady >= Int(DayRecord.enough) || sums.pressure > 0 else { return nil }
            var record = DayRecord(day: UInt16(clamping: day), rpmBin: key.rpm, powerBin: key.power, curve: key.curve)
            record.steady = UInt16(clamping: sums.steady)
            record.minutes = UInt16(clamping: sums.minutes)
            record.pressure = UInt16(clamping: sums.pressure)
            if sums.steady > 0 {
                let n = Double(sums.steady)
                record.temperature = Float(sums.temperature / n)
                record.power = Float(sums.power / n)
                record.fan = Float(sums.fan / n)
            }
            record.tracking = mean(sums.tracking)
            record.jitter = mean(sums.jitter)
            record.dieOffset = mean(sums.die)
            record.ssdOffset = mean(sums.ssd)
            return record
        }.sorted { ($0.rpmBin, $0.powerBin, $0.curve) < ($1.rpmBin, $1.powerBin, $1.curve) }
    }

    static func steady(_ record: MinuteRecord, in byMinute: [UInt32: MinuteRecord]) -> Bool {
        guard record.valid >= 55, record.minute >= UInt32(window) else { return false }
        var temperatures: [Double] = [], fans: [Double] = [], powers: [Double] = []
        for minute in (record.minute - UInt32(window) + 1)...record.minute {
            guard let earlier = byMinute[minute], earlier.state != 3,
                  earlier.flags.isDisjoint(with: [.start, .config]),
                  let temperature = earlier.temperature, let fan = earlier.fanActual, let power = earlier.power
            else { return false }
            temperatures.append(temperature)
            fans.append(fan)
            powers.append(power)
        }
        let meanPower = powers.reduce(0, +) / Double(powers.count)
        return temperatures.max()! - temperatures.min()! <= 2 && fans.max()! - fans.min()! <= 150
            && powers.max()! - powers.min()! <= 0.15 * meanPower
    }
}

/// Little-endian encoding of the record formats.
struct Bytes {
    var data: [UInt8] = []

    mutating func u32(_ value: UInt32) { data += withUnsafeBytes(of: value.littleEndian, Array.init) }
    mutating func u16(_ value: UInt16) { data += withUnsafeBytes(of: value.littleEndian, Array.init) }
    /// A value in units of 1 / `scale`, 0 for none, clamped to what fits.
    mutating func u16(_ value: Double?, _ scale: Double) {
        guard let value, value.isFinite else { return u16(UInt16(0)) }
        u16(UInt16(min(max((value * scale).rounded(), 1), 65535)))
    }
    mutating func f32(_ value: Float) { u32(value.bitPattern) }
}

struct Reader {
    private let data: [UInt8]
    private var offset = 0

    init(_ data: [UInt8]) { self.data = data }

    mutating func u8() -> UInt8 { defer { offset += 1 }; return data[offset] }
    mutating func u16raw() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
    mutating func u32() -> UInt32 { UInt32(u16raw()) | UInt32(u16raw()) << 16 }
    mutating func u16(_ scale: Double) -> Double? {
        let raw = u16raw()
        return raw == 0 ? nil : Double(raw) / scale
    }
    mutating func f32() -> Float { Float(bitPattern: u32()) }
}
