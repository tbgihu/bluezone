import Foundation

/// One value a day for one operating condition, oldest first: the steady-minute weighted mean of that day's
/// matching records.
struct DailySeries {
    var days: [Int] = []
    var values: [Double] = []
    var minutes: [Int] = []
    /// The day's mean power in that condition, W.
    var power: [Double] = []

    /// The baseline (the first 14 days) and the test window (up to the newest 14 days of the 28 up to `today`, at
    /// least 10, all after the baseline) as of `today`, or `nil` while there isn't enough of either.
    func windows(today: Int) -> (baseline: [Double], recent: [Double], minutes: Int, power: (before: Double, now: Double))? {
        let end = count(through: today)
        guard end >= Sniffler.baselineDays + Sniffler.minimumRecent else { return nil }
        let start = max(Sniffler.baselineDays, count(through: today - Sniffler.recentSpan), end - Sniffler.windowDays)
        guard end - start >= Sniffler.minimumRecent else { return nil }
        return (Array(values[..<Sniffler.baselineDays]), Array(values[start..<end]), minutes[start..<end].reduce(0, +),
                (Stats.median(Array(power[..<Sniffler.baselineDays])), Stats.median(Array(power[start..<end]))))
    }

    /// The number of days up to and including `day`.
    func count(through day: Int) -> Int {
        var (low, high) = (0, days.count)
        while low < high {
            let middle = (low + high) / 2
            if days[middle] <= day { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Groups `records` (with enough steady minutes) by `key` into series of `value`.
    static func group<Key: Hashable>(_ records: [DayRecord], key: (DayRecord) -> Key?,
                                     value: (DayRecord) -> Double?) -> [Key: DailySeries] {
        var sums: [Key: [Int: (value: Double, power: Double, minutes: Int)]] = [:]
        for record in records where record.steady >= DayRecord.enough {
            guard let key = key(record), let value = value(record), value.isFinite else { continue }
            let weight = Double(record.steady)
            let sum = sums[key, default: [:]][Int(record.day)] ?? (0, 0, 0)
            sums[key, default: [:]][Int(record.day)] = (sum.value + value * weight, sum.power + Double(record.power) * weight,
                                                        sum.minutes + Int(record.steady))
        }
        return sums.mapValues { byDay in
            var series = DailySeries()
            for (day, sum) in byDay.sorted(by: { $0.key < $1.key }) {
                series.days.append(day)
                series.values.append(sum.value / Double(sum.minutes))
                series.power.append(sum.power / Double(sum.minutes))
                series.minutes.append(sum.minutes)
            }
            return series
        }
    }
}

extension Sniffler {
    /// The daily detectors, over every condition's series from the baseline on, built once per evaluation.
    struct Series {
        struct Bin: Hashable { let rpm: UInt8, power: UInt8 }
        struct Load: Hashable { let power: UInt8, curve: UInt8 }

        var resistance: [Bin: DailySeries] = [:]
        var temperature: [Load: DailySeries] = [:]
        var tracking: [UInt8: DailySeries] = [:]
        var jitter: [UInt8: DailySeries] = [:]
        var dieOffset: [Bin: DailySeries] = [:]
        var ssdOffset: [Bin: DailySeries] = [:]
        /// Minutes under thermal pressure, steady or not, per power bin and day.
        var pressure: [UInt8: DailySeries] = [:]

        static func all(_ records: [DayRecord]) -> Series {
            var series = Series()
            let bin = { (r: DayRecord) in Bin(rpm: r.rpmBin, power: r.powerBin) }
            series.resistance = DailySeries.group(records, key: bin, value: { $0.resistance })
            series.dieOffset = DailySeries.group(records, key: bin, value: { Double($0.dieOffset) })
            series.ssdOffset = DailySeries.group(records, key: bin, value: { Double($0.ssdOffset) })
            series.tracking = DailySeries.group(records, key: { $0.rpmBin }, value: { Double($0.tracking) })
            series.jitter = DailySeries.group(records, key: { $0.rpmBin }, value: { Double($0.jitter) })
            series.temperature = DailySeries.group(records, key: { $0.curve != 0 ? Load(power: $0.powerBin, curve: $0.curve) : nil },
                                                   value: { Double($0.temperature) })
            var pressure: [UInt8: [Int: Int]] = [:]
            for record in records { pressure[record.powerBin, default: [:]][Int(record.day), default: 0] += Int(record.pressure) }
            series.pressure = pressure.mapValues { byDay in
                var series = DailySeries()
                for (day, minutes) in byDay.sorted(by: { $0.key < $1.key }) {
                    series.days.append(day)
                    series.values.append(Double(minutes))
                }
                return series
            }
            return series
        }

        /// S1: thermal resistance (control temperature per watt) in each fan speed and power bin. A bin triggers
        /// when it rose by 15 % or more, and by more than a room change could explain at its power (the rise times
        /// the recent power is the temperature it adds); the finding needs the bins that trigger to hold at least
        /// half of the recent steady minutes.
        func cooling(today: Int) -> Double? {
            var minutes = 0, triggered = 0, effect = 0.0
            for series in resistance.values {
                guard let (baseline, recent, recentMinutes, power) = series.windows(today: today) else { continue }
                minutes += recentMinutes
                let (before, now) = (Stats.median(baseline), Stats.median(recent))
                guard now / before - 1 >= 0.15, (now - before) * power.now > Sniffler.roomSwing,
                      Stats.mannWhitney(recent, greaterThan: baseline) < Sniffler.significance else { continue }
                triggered += recentMinutes
                effect = max(effect, now / before - 1)
            }
            return minutes > 0 && triggered * 2 >= minutes && triggered > 0 ? effect : nil
        }

        /// S2: the control temperature at each power level on the same curve, at any fan speed, while Bluezone
        /// drives the fan. As the curve speeds the fan up when it's warmer, a cooling loss shows here rather than
        /// in S1. So does a warmer room, by up to the room's own change and no more: a rise must exceed the
        /// 10 °C a room may change by. Like for like: the recent power must be within 5 % of the baseline's, as a
        /// power level can hold a different mix of loads from one month to the next.
        func warmer(today: Int) -> Double? {
            var effect: Double?
            for series in temperature.values {
                guard let (baseline, recent, _, power) = series.windows(today: today) else { continue }
                let shift = Stats.median(recent) - Stats.median(baseline)
                guard shift > Sniffler.roomSwing, shift > effect ?? 0, abs(power.now - power.before) <= 0.05 * power.before,
                      Stats.mannWhitney(recent, greaterThan: baseline) < Sniffler.significance else { continue }
                effect = shift
            }
            return effect
        }

        /// S3a: in each fan speed bin, the tracking error (well beyond its own spread, and by 2 % of the target
        /// or more) or the jitter within a minute (at least doubled, and by 0.5 % of the fan's maximum or more).
        func tracking(today: Int, fan: Fan) -> Double? {
            var effect: Double?
            for series in tracking.values {
                guard let (baseline, recent, _, _) = series.windows(today: today) else { continue }
                let shift = Stats.median(recent) - Stats.median(baseline)
                if shift >= 0.02, shift >= 3 * Stats.spread(baseline),
                   Stats.mannWhitney(recent, greaterThan: baseline) < Sniffler.significance {
                    effect = max(effect ?? 0, shift)
                }
            }
            for series in jitter.values {
                guard let (baseline, recent, _, _) = series.windows(today: today) else { continue }
                let (before, now) = (Stats.median(baseline), Stats.median(recent))
                if now >= 2 * before, now - before >= 0.005 * fan.maximum,
                   Stats.mannWhitney(recent, greaterThan: baseline) < Sniffler.significance {
                    effect = max(effect ?? 0, now / max(before, 1) - 1)
                }
            }
            return effect
        }

        /// S4b: the control and SSD temperatures' offsets from the PMU die sensor in each fan speed and power bin:
        /// a shift either way of 1.5 °C or more, and of 3 times the baseline's own spread.
        func drift(today: Int) -> Double? {
            var effect: Double?
            for series in dieOffset.values.map({ $0 }) + ssdOffset.values.map({ $0 }) {
                guard let (baseline, recent, _, _) = series.windows(today: today) else { continue }
                let shift = Stats.median(recent) - Stats.median(baseline)
                guard abs(shift) >= 1.5, abs(shift) >= 3 * Stats.spread(baseline), abs(shift) > abs(effect ?? 0) else { continue }
                let p = min(Stats.mannWhitney(recent, greaterThan: baseline), Stats.mannWhitney(baseline, greaterThan: recent))
                if 2 * p < Sniffler.significance { effect = shift }
            }
            return effect
        }

        /// S5: 60 or more minutes under thermal pressure on each of 3 of the last 7 days, at a power level that had
        /// none in its 14 baseline days.
        func pressure(today: Int) -> Double? {
            var effect: Double?
            for series in pressure.values {
                guard series.days.count > Sniffler.baselineDays,
                      series.values.prefix(Sniffler.baselineDays).allSatisfy({ $0 == 0 }) else { continue }
                var index = series.count(through: today) - 1
                var pressured = 0
                while index >= Sniffler.baselineDays && series.days[index] > today - 7 {
                    if series.values[index] >= 60 { pressured += 1 }
                    index -= 1
                }
                if pressured >= 3 { effect = max(effect ?? 0, Double(pressured)) }
            }
            return effect
        }
    }
}
