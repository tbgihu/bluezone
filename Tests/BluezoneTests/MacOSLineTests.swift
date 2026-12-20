import Foundation
import Testing
@testable import BluezoneCore

/// macOS's line in the window: what counts towards it, and what is kept of it.
@MainActor
@Suite struct MacOSLineTests {
    /// A line of one fan, after `seconds` at each temperature with the fan at that target.
    private func line(_ spells: [(temperature: Double, target: Double, seconds: Int)]) -> MacOSLine {
        var line = MacOSLine(model: "Mac99,1", fans: 1)
        for spell in spells { for _ in 0..<spell.seconds { line.observe([spell.target], at: spell.temperature) } }
        return line
    }

    @Test func itIsTheAverageWhereMacOSWasSeenEnough() {
        // The last 30 s wait for what comes next; a minute at a degree is enough.
        #expect(line([(60.2, 1500, 89)]).measured == [Measured(from: 0, typical: [])])
        #expect(line([(60.2, 1500, 90)]).measured == [Measured(from: 60, typical: [1500])])
        let seen = line([(60.2, 1500, 120), (62.9, 1510, 90), (62.9, 1514, 90), (64.1, 1514, 60)]).measured[0]
        #expect(seen.from == 60 && seen.typical == [1500, nil, 1512])
        #expect(seen.seen.map(\.degree) == [60, 62] && seen.seen.map(\.rpm) == [1500, 1512])
        // A fan macOS stopped has a line too.
        #expect(line([(50, 0, 100)]).measured[0].seen.map(\.rpm) == [0])
    }

    /// A load comes and goes: the chip heats and cools in seconds, macOS's fan follows 20 s later over a minute and a
    /// half. Neither the hot chip with the idle fan nor the cool chip with the loaded fan is macOS's line.
    @Test func theEndsOfALoadDontCount() {
        let rig = Rig(preset: .off)
        var target = 1000.0
        for second in 0..<(4 * 1200) {
            rig.temperature = (second % 1200 < 600 ? 104 : 52) + Double(second % 2) / 100
            let aim = second >= 20 && (second - 20) % 1200 < 600 ? 2950.0 : 1000
            target += min(23, max(-23, aim - target))
            rig.smc.macOSTarget = target
            rig.run()
        }
        let line = rig.supervisor.macOS.measured[0]
        #expect(line.seen.first?.degree == 52 && line.seen.last?.degree == 104)
        #expect(line.typical.first! == 1000 && line.typical.last! == 2950)
    }

    /// The chip's hottest spot jumps between 94 and 116 °C within seconds: the recorded load still draws a line.
    @Test func aSwingingLoadIsLearned() {
        var line = MacOSLine(model: "Mac99,1", fans: 1)
        for _ in 0..<3 {
            for reading in Recording.swings { for _ in 0..<2 { line.observe([reading.target], at: reading.temperature) } }
        }
        let seen = line.measured[0].seen
        #expect(seen.count >= 10 && seen.allSatisfy { (2850...2950).contains($0.rpm) }, "\(seen)")
    }

    /// Only macOS's own speeds: not while Bluezone has the fan, nor while macOS brings it down from Bluezone's speed.
    @Test func onlyMacOSIsLearned() {
        let rig = Rig()
        rig.temperature = 95
        rig.run(300)
        #expect(rig.target == 4900)
        #expect(rig.supervisor.macOS.measured[0].seen.isEmpty)
        rig.choose(.off)
        var target = 4900.0
        for second in 0..<600 {
            rig.temperature = 95 + Double(second % 2) / 100
            target = max(2000, target - 23)
            rig.smc.macOSTarget = target
            rig.run()
        }
        #expect(rig.supervisor.macOS.measured[0].seen.map(\.rpm) == [2000])
    }

    /// A failed check may leave a speed of Bluezone's on the fan, which isn't macOS's answer to anything.
    @Test func nothingIsLearnedAfterAFailedCheck() {
        let smc = FakeSMC()
        smc.macOSSets = false
        let rig = FanCheckTests.checked(smc)
        #expect(rig.supervisor.checkStatus.state == .failed)
        rig.run(600)
        #expect(rig.supervisor.macOS.measured[0].seen.isEmpty)
    }

    @Test func itIsKeptForThisMacAlone() throws {
        let saved = try JSONEncoder().encode(line([(60, 1500, 120)]))
        let read = try JSONDecoder().decode(MacOSLine.self, from: saved)
        #expect(read == line([(60, 1500, 120)]))
        #expect(read.fits(model: "Mac99,1", fans: 1))
        #expect(!read.fits(model: "Mac99,2", fans: 1) && !read.fits(model: "Mac99,1", fans: 2))
        #expect(Rig(preset: .off, macOS: read).supervisor.macOS == read)
        #expect(Rig(smc: FakeSMC(fans: 2), preset: .off, macOS: read).supervisor.macOS == MacOSLine(model: "Mac99,1", fans: 2))
    }

    /// A file of another version or shape is no line, and no number in one stops the controller.
    @Test func aDamagedFileIsNoLine() throws {
        let saved = try JSONEncoder().encode(line([(60, 1500, 120)]))
        let object = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        func decoded(_ change: (inout [String: Any]) -> Void) throws -> MacOSLine? {
            var changed = object
            change(&changed)
            return try? JSONDecoder().decode(MacOSLine.self, from: JSONSerialization.data(withJSONObject: changed))
        }
        #expect(try decoded { _ in } != nil)
        #expect(try decoded { $0["version"] = MacOSLine.version + 1 } == nil)
        #expect(try decoded { $0["version"] = nil } == nil)
        #expect(try decoded { $0["typical"] = [[1, 2, 3]] } == nil)
        #expect(try decoded { $0["seconds"] = [] as [[Double]] } == nil)
        let huge = Array(repeating: 1e300, count: MacOSLine.degrees)
        let clamped = try #require(try decoded { $0["seconds"] = [huge]; $0["typical"] = [huge] })
        #expect(clamped.measured[0].seen.allSatisfy { $0.rpm == 65000 })
    }

    /// Nor does a reading the SMC got wrong.
    @Test func anAbsurdTargetStopsNothing() {
        #expect(line([(60, 1e30, 120)]).measured[0].seen.map(\.rpm) == [65000])
        #expect(line([(60, -1e30, 120)]).measured[0].seen.map(\.rpm) == [0])
        #expect(line([(60, .infinity, 120)]).measured[0].seen.map(\.rpm) == [65000])
        #expect(line([(60, .nan, 120)]).measured[0].seen.isEmpty)
    }

    @Test func aStatusWithoutItStillDecodes() throws {
        let data = try JSONEncoder().encode(Status(state: .off))
        #expect(!String(decoding: data, as: UTF8.self).contains("measured"))
        #expect(Wire.decode(Status.self, from: data)?.measured == nil)
        var status = Status(state: .off)
        status.measured = line([(60, 1500, 120)]).measured
        #expect(Wire.decode(Status.self, from: try JSONEncoder().encode(status)) == status)
    }
}
