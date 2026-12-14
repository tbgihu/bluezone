import Foundation
import Testing
@testable import BluezoneCore

/// A Mac's days as `DayRecord`s, from a simple model of a healthy machine under the 24/7 curve: the die settles
/// where the curve's fan speed and the heatsink's resistance at that speed meet, in a room that follows the seasons
/// (±4 °C) and changes from day to day (1 °C). Sensors read with noise; the controller's hysteresis leaves the fan
/// anywhere up to 4 °C's worth faster than the curve. Faults are added on top.
struct Machine24 {
    enum Schedule: String, CaseIterable, CustomTestStringConvertible {
        /// The same load around the clock.
        case constant
        /// A working day of load on weekdays, idle otherwise.
        case office
        /// A few loads a day, from a handful the machine runs.
        case varied
        var testDescription: String { rawValue }
    }

    var schedule: Schedule
    var random: Random
    let fan = Fan(index: 0, mode: "F0Md", minimum: 1000, maximum: 4900)
    var curve = Preset.sustained.curve!
    var curveID: UInt8 = 1
    /// The machine's loads, W, and its idle power.
    var loads: [Double]
    let idle: Double
    let season: Double
    /// Faults: the heatsink's resistance as a multiple of the new one, by day; offsets of the control sensor and
    /// the fan's jitter; minutes under thermal pressure a day.
    var resistance: (Int) -> Double = { _ in 1 }
    var sensorOffset: (Int) -> Double = { _ in 0 }
    var jitter: (Int) -> Double = { _ in 8 }
    var pressure: (Int) -> Int = { _ in 0 }

    init(_ schedule: Schedule, seed: UInt64) {
        self.schedule = schedule
        var random = Random(state: seed &* 0x9e37_79b9_7f4a_7c15 &+ 1)
        idle = 5.5 + 2 * random.uniform()
        loads = (0..<4).map { _ in 15 + 70 * random.uniform() }
        season = 365 * random.uniform()
        self.random = random
    }

    /// The heatsink's resistance at a fan speed, °C/W above the room.
    func ohms(_ rpm: Double, day: Int) -> Double { (0.5 + 1.2 * pow(1000 / rpm, 0.7)) * resistance(day) }

    mutating func records(day: Int) -> [DayRecord] {
        let room = 22 + 4 * sin(2 * .pi * (Double(day) + season) / 365) + random.normal()
        var segments: [(power: Double, minutes: Int)] = []
        switch schedule {
        case .constant:
            segments = [(loads[0], 1380)]
        case .office:
            segments = day % 7 < 5 ? [(loads[0], 480), (idle, 840)] : [(idle, 1380)]
        case .varied:
            segments = (0..<3).map { _ in (loads[Int(random.uniform() * 4)], 60 + Int(random.uniform() * 340)) } + [(idle, 300)]
        }
        return segments.map { segment in
            let power = segment.power + 0.3 * random.normal()
            let lead = 4 * random.uniform()                             // hysteresis: up to 4 °C ahead of the die
            var rpm = fan.minimum, temperature = room
            for _ in 0..<60 {
                temperature = room + power * ohms(rpm, day: day)
                rpm += (fan.clamp(curve.percent(at: temperature + lead) / 100 * fan.maximum) - rpm) / 2
            }
            let actual = rpm + 15 * random.normal()
            let measured = temperature + sensorOffset(day) + 0.3 * random.normal()
            var record = DayRecord(day: UInt16(day), rpmBin: UInt8(actual / DayRecord.rpmBinWidth),
                                   powerBin: UInt8(power / DayRecord.powerBinWidth), curve: curveID)
            record.steady = UInt16(segment.minutes)
            record.minutes = UInt16(segment.minutes)
            record.temperature = Float(measured)
            record.power = Float(power)
            record.fan = Float(actual)
            record.tracking = Float(0.004 + 0.002 * random.normal())
            record.jitter = Float(max(jitter(day) + 2 * random.normal(), 0))
            record.dieOffset = Float(measured - (temperature + 9 + 0.3 * random.normal()))
            record.ssdOffset = Float(-40 + 0.5 * random.normal())
            record.pressure = UInt16(pressure(day))
            return record
        }
    }

    /// Runs `days` days, evaluating once a day as the controller does; returns every finding made.
    mutating func run(days: ClosedRange<Int>, sniffler: inout Sniffler, history: inout [DayRecord],
                      every step: Int = 1) -> [Finding] {
        var found: [Finding] = []
        for day in days {
            history += records(day: day)
            if (day - days.lowerBound) % step == step - 1 || day == days.upperBound {
                found += sniffler.evaluate(through: day, days: history, fan: fan)
            }
        }
        return found
    }
}

@Suite struct SnifflerTests {
    static let seeds = 100
    /// Two years of a healthy Mac, over 1,000 machines on each schedule: not one finding. Evaluated in one go each
    /// (the same as daily, as `evaluationIsIdempotent` shows) to keep the run short.
    @Test(arguments: Machine24.Schedule.allCases, 0..<10)
    func healthyMachinesFindNothing(_ schedule: Machine24.Schedule, batch: Int) {
        for seed in UInt64(batch * Self.seeds)..<UInt64(batch * Self.seeds + Self.seeds) {
            var machine = Machine24(schedule, seed: seed)
            var sniffler = Sniffler()
            var history: [DayRecord] = []
            let found = machine.run(days: 2000...2729, sniffler: &sniffler, history: &history, every: 730)
            #expect(found.isEmpty, "seed \(seed): \(found.map(\.text))")
        }
    }

    /// Six months at the fan's maximum, with the seasons: time at maximum is never a finding.
    @Test func monthsAtMaximumFanFindNothing() {
        var machine = Machine24(.constant, seed: 7)
        machine.curve = Curve([.init(30, 100), .init(110, 100)])
        machine.curveID = 77
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        #expect(machine.run(days: 2000...2182, sniffler: &sniffler, history: &history).isEmpty)
        #expect(history.allSatisfy { $0.rpmBin >= 19 })
    }

    /// A different curve changes the temperatures it runs at, but only against its own baseline.
    @Test func changingTheCurveFindsNothing() {
        for seed in UInt64(0)..<20 {
            var machine = Machine24(.varied, seed: seed)
            var sniffler = Sniffler()
            var history: [DayRecord] = []
            var found = machine.run(days: 2000...2099, sniffler: &sniffler, history: &history)
            machine.curve = Preset.everyday.curve!
            machine.curveID = 2
            found += machine.run(days: 2100...2299, sniffler: &sniffler, history: &history)
            #expect(found.isEmpty, "seed \(seed): \(found.map(\.text))")
        }
    }

    /// Dust building up at the fan's maximum, under a heavy load: the heatsink's resistance climbs 30 % over 120
    /// days. The finding comes once the rise per watt passes 15 %, not before, and within about three weeks of it.
    @Test func dustAtMaximumFanIsFoundOnceItMatters() throws {
        var machine = Machine24(.constant, seed: 3)
        machine.loads = [62]
        machine.curve = Curve([.init(30, 100), .init(110, 100)])
        machine.curveID = 77
        machine.resistance = { 1 + 0.3 * min(max(Double($0 - 2100), 0), 120) / 120 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        let found = machine.run(days: 2000...2400, sniffler: &sniffler, history: &history)
        let cooling = try #require(found.first { $0.kind == .cooling })
        // The day the resistance per watt, over a week, is 15 % above the baseline's.
        let perWatt = { (day: Int) in Stats.median(history.filter { abs(Int($0.day) - day) <= 3 }.map(\.resistance)) }
        let before = perWatt(2007)
        let crossed = try #require((2014...2400).first { perWatt($0) >= 1.15 * before })
        let day = Sniffler.day(of: cooling.since)
        #expect(day >= crossed - 3, "found on \(day), crossed on \(crossed)")
        #expect(day + Sniffler.persistence <= crossed + 28, "found on \(day), crossed on \(crossed)")
        #expect(cooling.effect >= 0.15)
        #expect(cooling.text.contains("the chip warms"))
    }

    /// Below the fan's maximum, the curve answers a weaker heatsink with fan speed: the same power runs warmer on the
    /// same curve, which S2 finds once it passes what a room could explain.
    @Test func dustBelowMaximumIsFoundAsWarmer() throws {
        var machine = Machine24(.constant, seed: 11)
        machine.resistance = { 1 + max(0, Double($0 - 2100)) / 100 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        let found = machine.run(days: 2000...2400, sniffler: &sniffler, history: &history)
        #expect(found.contains { $0.kind == .warmer || $0.kind == .cooling })
    }

    @Test func aRougherFanIsFound() throws {
        var machine = Machine24(.office, seed: 5)
        machine.jitter = { $0 >= 2100 ? 60 : 8 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        let found = machine.run(days: 2000...2160, sniffler: &sniffler, history: &history)
        let tracking = try #require(found.first { $0.kind == .tracking })
        #expect((2100...2130).contains(Sniffler.day(of: tracking.since)))
        #expect(found.allSatisfy { $0.kind == .tracking })
    }

    @Test func aDriftingSensorIsFound() throws {
        var machine = Machine24(.varied, seed: 9)
        machine.sensorOffset = { $0 >= 2100 ? 3 : 0 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        let found = machine.run(days: 2000...2160, sniffler: &sniffler, history: &history)
        let drift = try #require(found.first { $0.kind == .drift })
        #expect(abs(drift.effect - 3) < 0.5)
        #expect(Sniffler.day(of: drift.since) >= 2100)
    }

    /// Thermal pressure where there was none: found after 3 such days, and only then.
    @Test func newThermalPressureIsFound() throws {
        var machine = Machine24(.constant, seed: 2)
        machine.loads = [42]
        machine.pressure = { $0 >= 2100 ? 90 : 0 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        var found = machine.run(days: 2000...2101, sniffler: &sniffler, history: &history)
        #expect(found.isEmpty)
        found = machine.run(days: 2102...2102, sniffler: &sniffler, history: &history)
        #expect(found.map(\.kind) == [.pressure])
        #expect(found.map { Sniffler.day(of: $0.since) } == [2102])
    }

    /// Thermal pressure at a power level that had it in the baseline too is how this Mac runs, not a change.
    @Test func familiarThermalPressureIsNothing() {
        var machine = Machine24(.constant, seed: 2)
        machine.loads = [42]
        machine.pressure = { _ in 90 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        #expect(machine.run(days: 2000...2200, sniffler: &sniffler, history: &history).isEmpty)
    }

    /// After cleaning, Reset Baseline starts over: the old finding goes, and the new state is the new normal.
    @Test func resettingTheBaseline() throws {
        var machine = Machine24(.office, seed: 5)
        machine.jitter = { $0 >= 2100 ? 60 : 8 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        _ = machine.run(days: 2000...2160, sniffler: &sniffler, history: &history)
        #expect(!sniffler.state.findings.isEmpty)
        sniffler.resetBaseline(day: 2160)
        #expect(sniffler.state.findings.isEmpty)
        #expect(machine.run(days: 2161...2400, sniffler: &sniffler, history: &history).isEmpty)
    }

    /// A finding clears after 7 days without its trigger.
    @Test func findingsClear() throws {
        var machine = Machine24(.constant, seed: 2)
        machine.loads = [42]
        machine.pressure = { (2100...2110).contains($0) ? 90 : 0 }
        var sniffler = Sniffler()
        var history: [DayRecord] = []
        _ = machine.run(days: 2000...2110, sniffler: &sniffler, history: &history)
        #expect(sniffler.state.findings.map(\.kind) == [.pressure])
        _ = machine.run(days: 2111...2130, sniffler: &sniffler, history: &history)
        #expect(sniffler.state.findings.isEmpty)
    }

    /// Evaluating day by day, or many days at once, or the same day again, comes to the same.
    @Test func evaluationIsIdempotent() {
        var machine = Machine24(.varied, seed: 4)
        machine.jitter = { $0 >= 2100 ? 60 : 8 }
        var history: [DayRecord] = []
        for day in 2000...2200 { history += machine.records(day: day) }
        var daily = Sniffler(), once = Sniffler()
        var found: [Finding] = []
        for day in 2000...2200 {
            found += daily.evaluate(through: day, days: history, fan: machine.fan)
            #expect(daily.evaluate(through: day, days: history, fan: machine.fan).isEmpty)
        }
        #expect(once.evaluate(through: 2200, days: history, fan: machine.fan) == found)
        #expect(once.state == daily.state)
        #expect(!found.isEmpty)
    }

    @Test func aStalledFanIsFoundWithin3Minutes() throws {
        var sniffler = Sniffler()
        let fan = Fan(index: 0, mode: "F0Md", minimum: 1000, maximum: 4900)
        var found: [(Int, Finding)] = []
        for minute in 0..<200 {
            var record = MinuteRecord(minute: 30_000_000 + UInt32(minute))
            record.state = 1
            record.valid = 60
            record.changes = 40
            record.power = 40
            record.fanTarget = 2600
            record.fanActual = (100..<110).contains(minute) ? 0 : 2590
            if let finding = sniffler.observe(record, fan: fan) { found.append((minute, finding)) }
        }
        #expect(found.map(\.0) == [102])
        #expect(found.first?.1.kind == .stall)
        #expect(sniffler.state.findings.isEmpty)                         // an hour later it cleared
    }

    @Test func aStaleSensorIsFoundWithin30Minutes() throws {
        var sniffler = Sniffler()
        var found: [(Int, Finding)] = []
        for minute in 0..<60 {
            var record = MinuteRecord(minute: 30_000_000 + UInt32(minute))
            record.valid = 60
            record.changes = minute >= 10 ? 0 : 30
            record.power = minute % 2 == 0 ? 12 : 40
            if let finding = sniffler.observe(record, fan: nil) { found.append((minute, finding)) }
        }
        #expect(found.map(\.0) == [39])
        #expect(found.first?.1.kind == .stale)
    }

    /// A sensor that holds still while the power doesn't change is just a quiet machine.
    @Test func aQuietMachineIsntStale() {
        var sniffler = Sniffler()
        for minute in 0..<600 {
            var record = MinuteRecord(minute: 30_000_000 + UInt32(minute))
            record.valid = 60
            record.power = 6.1
            #expect(sniffler.observe(record, fan: nil) == nil)
        }
    }

    @Test func notificationsAndAcknowledgement() throws {
        var sniffler = Sniffler()
        sniffler.state.findings = [Finding(kind: .drift, since: Sniffler.date(ofDay: 2100), effect: -2.04)]
        let id = sniffler.state.findings[0].id
        #expect(id == "drift-\(Int(Sniffler.date(ofDay: 2100).timeIntervalSince1970))")
        sniffler.delivered([id])
        #expect(sniffler.state.findings[0].delivered && !sniffler.state.findings[0].acknowledged)
        sniffler.acknowledge(id)
        #expect(sniffler.state.findings[0].acknowledged)
        #expect(sniffler.state.findings[0].text == "A temperature sensor reads \(Format.temperature(2, digits: 1)) off the others "
                + "since \(Format.day(Sniffler.date(ofDay: 2100))).")
        #expect(Wire.decode(SnifflerState.self, from: Wire.encode(sniffler.state)) == sniffler.state)
    }
}

@Suite struct StatsTests {
    @Test func robustStatistics() {
        #expect(Stats.median([3, 1, 2]) == 2)
        #expect(Stats.median([4, 1, 2, 3]) == 2.5)
        #expect(Stats.spread([1, 2, 3, 4, 100]) == 1.4826)
    }

    @Test func mannWhitney() {
        let low = (0..<14).map(Double.init), high = (0..<14).map { Double($0) + 20 }
        #expect(Stats.mannWhitney(high, greaterThan: low) < 0.001)
        #expect(Stats.mannWhitney(low, greaterThan: high) > 0.999)
        #expect(Stats.mannWhitney(low, greaterThan: low) > 0.4)
        #expect(Stats.mannWhitney(Array(repeating: 1, count: 10), greaterThan: Array(repeating: 1, count: 14)) == 1)
    }
}
