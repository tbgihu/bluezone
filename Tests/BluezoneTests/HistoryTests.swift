import Foundation
import Testing
@testable import BluezoneCore

@Suite struct HistoryTests {
    static let minute: UInt32 = 29_000_000                              // 2025-02-19 UTC

    static func record(_ minute: UInt32, temperature: Double = 80, fan: Double = 2600, power: Double = 40) -> MinuteRecord {
        var record = MinuteRecord(minute: minute)
        record.temperature = temperature
        record.temperatureMax = temperature + 0.4
        record.power = power
        record.fanActual = fan
        record.fanTarget = fan + 10
        record.fanJitter = 6.5
        record.die = temperature + 9
        record.ssd = 44
        record.state = 1
        record.valid = 60
        record.changes = 31
        record.curve = 1
        return record
    }

    @Test func minuteRecordsRoundTrip() throws {
        var record = Self.record(Self.minute)
        record.flags = [.maximum, .targetMoved]
        record.pressure = 2
        record.reference = nil
        let bytes = record.bytes
        #expect(bytes.count == MinuteRecord.size)
        #expect(MinuteRecord(bytes) == record)
        #expect(Array(bytes[0..<4]) == [0x40, 0x81, 0xba, 0x01])
        #expect(MinuteRecord(Array(repeating: 0, count: 32)) == nil)
        #expect(MinuteRecord(bytes.dropLast()) == nil)
    }

    @Test func dayRecordsRoundTrip() {
        var record = DayRecord(day: 2100, rpmBin: 10, powerBin: 8, curve: 1)
        record.steady = 600
        record.temperature = 80.5
        record.power = 41
        record.fan = 2620
        record.jitter = 7
        record.pressure = 3
        record.minutes = 700
        let bytes = record.bytes
        #expect(bytes.count == DayRecord.size)
        #expect(DayRecord(bytes) == record)
        #expect(DayRecord(bytes)!.tracking.isNaN)
    }

    /// A minute's ticks: means, the maximum, how often the sensor moved, the fan's jitter and the flags.
    @Test func accumulatingAMinute() throws {
        var accumulator = MinuteAccumulator()
        let start = Date(timeIntervalSince1970: TimeInterval(Self.minute) * 60)
        accumulator.mark(.start)
        for second in 0..<60 {
            let tick = Tick(time: start + Double(second), raw: second < 30 ? 80 : 81, temperature: second < 30 ? 80 : 82,
                            fans: [FanReading(actual: second % 2 == 0 ? 2590 : 2610, target: 4900, mode: 1)],
                            ssd: second % 10 == 0 ? 45 : nil, power: second % 10 == 0 ? 40 : nil, die: nil, reference: nil,
                            state: .controlling)
            #expect(accumulator.add(tick, pressure: second == 7 ? 1 : 0, curve: 1, fanMaximum: 4900) == nil)
        }
        let next = Tick(time: start + 60, raw: 81, temperature: 82, fans: [], ssd: nil, power: nil, die: nil, reference: nil,
                        state: .controlling)
        let finished = accumulator.add(next, pressure: 0, curve: 1, fanMaximum: 4900)
        let record = try #require(finished)
        #expect(record.minute == Self.minute)
        #expect(record.temperature == 81 && record.temperatureMax == 82)
        #expect(record.fanActual == 2600 && record.fanJitter == 10)
        #expect(record.power == 40 && record.ssd == 45 && record.die == nil)
        #expect(record.valid == 60 && record.changes == 1 && record.pressure == 1)
        #expect(record.flags == [.start, .maximum])
        #expect(record.state == 1 && record.curve == 1)
    }

    static func day(_ day: Int, temperature: (Int) -> Double = { _ in 80 }, flag: Int? = nil) -> [MinuteRecord] {
        let first = UInt32(day + 18262) * 1440
        return (first - 9..<first + 1440).map { minute in
            var record = Self.record(minute, temperature: temperature(Int(minute) - Int(first)))
            if Int(minute) - Int(first) == flag { record.flags = [.config] }
            return record
        }
    }

    @Test func aSteadyDay() throws {
        let records = DayAggregator.aggregate(day: 2100, minutes: Self.day(2100))
        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.steady == 1440 && record.minutes == 1440)
        #expect(record.rpmBin == 10 && record.powerBin == 8 && record.curve == 1)
        #expect(record.temperature == 80 && record.dieOffset == -9 && record.ssdOffset == -45)
        #expect(abs(record.tracking - 10 / 2610) < 1e-6)
    }

    /// A change in the configuration and the 9 minutes after it aren't steady, nor is a temperature still moving.
    @Test func unsteadyMinutes() throws {
        let changed = DayAggregator.aggregate(day: 2100, minutes: Self.day(2100, flag: 600))
        #expect(changed.first?.steady == 1430)
        // Warming 1 °C a minute for 20 minutes: the 10-minute windows that span more than 2 °C end at minutes 3 to 26.
        let ramp = DayAggregator.aggregate(day: 2100, minutes: Self.day(2100, temperature: { 60 + Double(min(max($0, 0), 20)) }))
        #expect(ramp.map(\.steady).reduce(0, +) == 1440 - 24)
        // A minute missing, and the 9 after it.
        let gap = Self.day(2100).filter { $0.minute % 1440 != 100 }
        let gapped = DayAggregator.aggregate(day: 2100, minutes: gap)
        #expect(gapped.map(\.steady) == [1439 - 9])
    }

    /// Too few steady minutes and no thermal pressure: no record.
    @Test func quietConditionsArentKept() {
        let minutes = Self.day(2100).filter { $0.minute % 1440 < 50 }
        #expect(DayAggregator.aggregate(day: 2100, minutes: minutes).isEmpty)
    }

    @Test func curveIDs() {
        var config = Config()
        config.preset = .sustained
        #expect(CurveID.of(config, state: .controlling) == 1)
        #expect(CurveID.of(config, state: .held(.fan, until: nil)) == 0)
        config.preset = .everyday
        #expect(CurveID.of(config, state: .controlling) == 2)
        config.preset = .custom
        config.custom = Curve([.init(50, 30), .init(90, 100)])
        let id = CurveID.of(config, state: .controlling)
        #expect(id >= 3)
        config.custom = Curve([.init(50, 30), .init(90, 99)])
        #expect(CurveID.of(config, state: .controlling) != id)
    }
}

@Suite struct HistoryStoreTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "bluezone-tests-\(UUID().uuidString)")
        return url
    }

    @Test func appendsAndReadsBack() throws {
        let store = try HistoryStore(folder: Self.folder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        let minutes = (0..<2000).map { HistoryTests.record(HistoryTests.minute + UInt32($0) * 20) }
        for minute in minutes { try store.append(minute) }
        let names = try FileManager.default.contentsOfDirectory(atPath: store.folder.path).sorted()
        #expect(names == ["minutes-2025-02.bin", "minutes-2025-03.bin"])
        #expect(store.minutes(from: minutes[0].minute, through: minutes.last!.minute) == minutes)
        #expect(store.minutes(from: minutes[10].minute, through: minutes[20].minute) == Array(minutes[10...20]))
        let day = DayAggregator.aggregate(day: 2100, minutes: HistoryTests.day(2100))
        try store.append(day)
        try store.append(day)
        #expect(store.dayRecords() == day + day)
    }

    /// A write cut short leaves a partial record: it is skipped when read and cut off before the next append.
    @Test func partialRecordsAreCutOff() throws {
        let store = try HistoryStore(folder: Self.folder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        let first = HistoryTests.record(HistoryTests.minute), second = HistoryTests.record(HistoryTests.minute + 1)
        try store.append(first)
        let file = store.folder.appending(path: "minutes-2025-02.bin")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(second.bytes.prefix(13)))
        try handle.close()
        #expect(store.minutes(from: 0, through: .max) == [first])
        try store.append(second)
        #expect(store.minutes(from: 0, through: .max) == [first, second])
        #expect(try Data(contentsOf: file).count == 64)
    }

    @Test func keeps13Months() throws {
        let store = try HistoryStore(folder: Self.folder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        for month in 0..<16 { try store.append(HistoryTests.record(HistoryTests.minute + UInt32(month) * 31 * 1440)) }
        try store.append([DayRecord(day: 1, rpmBin: 1, powerBin: 1, curve: 0)])
        store.prune(now: Date(timeIntervalSince1970: TimeInterval(HistoryTests.minute + 15 * 31 * 1440) * 60))
        let names = try FileManager.default.contentsOfDirectory(atPath: store.folder.path)
        #expect(names.filter { $0.hasPrefix("minutes-") }.count == 13)
        #expect(names.contains("days.bin"))
        #expect(!names.contains("minutes-2025-02.bin"))
    }

    @Test func snifflerStateRoundTrips() throws {
        let store = try HistoryStore(folder: Self.folder())
        defer { try? FileManager.default.removeItem(at: store.folder) }
        #expect(store.loadState() == SnifflerState())
        var state = SnifflerState()
        state.baseline = 2000
        state.evaluated = 2100
        state.streaks[.cooling] = .init(on: 3, off: 0, since: 2098)
        try store.save(state)
        #expect(store.loadState() == state)
    }
}
