import Foundation
import Testing
@testable import BluezoneCore

/// The supervisor on simulated hardware: a Mac mini's fan, `TCMz` changing every second unless a test says not.
@MainActor
final class Rig {
    let smc: FakeSMC
    let supervisor: Supervisor
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var temperature = 80.0
    /// The sensor changes by a hundredth of a degree each tick, as a die sensor does.
    var wobble = true

    static let key = FanCheck.Key(model: "Mac99,1", system: "99A1")
    static let passed = FanCheck.Record(passed: key)

    /// `record` defaults to a fan check passed.
    init(smc: FakeSMC = FakeSMC(), preset: Preset? = .sustained, crashLoop: Bool = false, macOS: MacOSLine? = nil,
         record: FanCheck.Record = passed) {
        self.smc = smc
        guard case .supported(let machine) = Discovery.discover(smc) else { fatalError("unsupported") }
        var config = Config()
        if let preset { config.preset = preset }
        supervisor = Supervisor(smc: smc, machine: machine, config: preset == nil ? nil : config,
                                macOS: macOS, record: record, key: Self.key,
                                about: ["Bluezone 9.9", "Mac99,1, macOS 99.1 (99A1)"], crashLoop: crashLoop, now: now,
                                wait: { smc.pass($0) })
    }

    /// Runs `seconds` ticks; returns the last.
    @discardableResult
    func run(_ seconds: Int = 1) -> Tick {
        var tick: Tick!
        for second in 0..<seconds {
            smc.set("TCMz", temperature + (wobble ? Double(second % 2) / 100 : 0))
            tick = supervisor.tick(now: now)
            smc.advance()
            now += 1
        }
        return tick
    }

    var mode: UInt8? { smc.stored("F0Md") }
    var target: Double? { smc.value("F0Tg") }

    func choose(_ preset: Preset) {
        var config = supervisor.config
        config.preset = preset
        supervisor.apply(config, now: now)
    }
}

@MainActor
@Suite struct SupervisorTests {
    /// Starting releases first; after that, Off writes nothing.
    @Test func offLeavesTheFanToMacOS() {
        let rig = Rig(preset: .off)
        #expect(rig.smc.fanWrites.map(\.0) == ["F0Md"] && rig.smc.fanWrites[0].1 == 0)
        rig.run(30)
        #expect(rig.supervisor.state == .off)
        #expect(rig.smc.writes.count == 1)
        #expect(rig.target == 2950)
    }

    /// Taking over starts from macOS's own speed: no step down, then the curve at the ramp rate.
    @Test func takesOverWithoutAStep() {
        let rig = Rig()
        #expect(rig.supervisor.state == .acquiring)
        rig.run()
        #expect(rig.supervisor.state == .controlling)
        #expect(rig.mode == 1)
        #expect(rig.smc.fanWrites.map { "\($0.0)=\(Int($0.1))" }.prefix(3) == ["F0Md=0", "F0Md=1", "F0Tg=2950"])
        // 80 °C asks for 53 %, 2,597 rpm: down from 2,950 at 0.8 % of 4,900 a second.
        rig.run(4)
        #expect(abs(rig.target! - (2950 - 4 * 39.2)) < 1)
        rig.run(6)
        #expect(abs(rig.target! - 2597) < 3)
    }

    @Test func offHandsTheFanBack() {
        let rig = Rig()
        rig.run(5)
        rig.choose(.off)
        #expect(rig.supervisor.state == .off)
        #expect(rig.mode == 0)
        rig.run(2)
        #expect(rig.target == 2950)
    }

    /// After a crash the fan may still be in mode 1: it goes to macOS first, then is taken from macOS's speed.
    @Test func releasesFirstAfterACrash() {
        let smc = FakeSMC(mode: 1)
        smc.set("F0Tg", 3300)
        let rig = Rig(smc: smc)
        #expect(smc.fanWrites.first! == ("F0Md", 0))
        #expect(rig.mode == 0 && rig.supervisor.state == .acquiring)
        rig.run()
        #expect(rig.supervisor.state == .controlling)
        #expect(rig.target! >= 2950)                                       // never below macOS's speed
    }

    @Test func releasesAfterACrashWhenOff() {
        let rig = Rig(smc: FakeSMC(mode: 1), preset: .off)
        #expect(rig.supervisor.state == .off)
        #expect(rig.mode == 0)
    }

    @Test func aConfigurationThatCantBeReadHoldsUntilAPresetIsChosen() {
        let rig = Rig(smc: FakeSMC(mode: 1), preset: nil)
        #expect(rig.supervisor.state == .held(.config, until: nil))
        #expect(rig.mode == 0)
        rig.run(4000)
        #expect(rig.supervisor.state == .held(.config, until: nil))
        rig.choose(.everyday)
        rig.run()
        #expect(rig.supervisor.state == .controlling)
    }

    @Test func aCrashLoopHoldsForAWhile() {
        let rig = Rig(crashLoop: true)
        guard case .held(.crashloop, let until?) = rig.supervisor.state else { Issue.record("not held"); return }
        #expect(until == rig.now + 60)
        rig.run(61)
        #expect(rig.supervisor.state == .controlling)
    }

    @Test func crashLoopCounter() {
        var starts: [TimeInterval] = []
        var loop = false
        for minute in 0..<4 { (starts, loop) = Supervisor.starts(starts, now: Double(minute * 60)) }
        #expect(!loop)
        (starts, loop) = Supervisor.starts(starts, now: 299)
        #expect(loop && starts.count == 5)
        // Spread over more than 10 minutes, or dated in the future, they don't count.
        #expect(!Supervisor.starts([0, 100, 200, 300], now: 700).loop)
        #expect(Supervisor.starts([5000, 100, 200, 300], now: 400).kept == [100, 200, 300, 400])
    }

    /// The SMC refusing the mode: 3 tries, then macOS keeps it, with a backoff of 1, 2, 4… minutes.
    @Test func aRefusedTakeoverIsHeldWithBackoff() {
        let smc = FakeSMC()
        smc.refuse["F0Md"] = 0x82
        let rig = Rig(smc: smc)
        var holds: [(at: Date, until: Date)] = []
        for _ in 0..<300 {
            let tick = rig.run()
            if case .held(.rejected, let until?) = tick.state, holds.last?.until != until { holds.append((tick.time, until)) }
        }
        #expect(holds.map { $0.until.timeIntervalSince($0.at) } == [60, 120, 240])
        #expect(rig.mode == 0)
    }

    @Test func refusedWritesAreHeld() {
        let rig = Rig()
        rig.run()
        rig.smc.refuse["F0Tg"] = 0x82
        rig.temperature = 90                                           // a new command each tick
        rig.run(3)
        #expect(rig.supervisor.state != .controlling)
        if case .held(.rejected, _) = rig.supervisor.state {} else { Issue.record("not held for rejected writes") }
        rig.smc.refuse["F0Md"] = nil
        #expect(rig.smc.byte("F0Md") == 0)
    }

    /// Someone else changing the fan: put back each time, until the fourth time in 10 minutes.
    @Test func reclaimsAreCounted() {
        let rig = Rig()
        rig.run(5)
        for change in 1...4 {
            rig.smc.set("F0Md", byte: 0)
            rig.run()
            if change < 4 {
                #expect(rig.supervisor.state == .controlling)
                #expect(rig.mode == 1)
                rig.run(60)
            }
        }
        if case .held(.reclaimed, _) = rig.supervisor.state {} else { Issue.record("not held after 4 reclaims") }
        #expect(rig.mode == 0)
    }

    @Test func reclaimsSpreadOutAreForgiven() {
        let rig = Rig()
        rig.run(5)
        for _ in 1...6 {
            rig.smc.set("F0Tg", 1000)
            rig.run(250)
        }
        #expect(rig.supervisor.state == .controlling)
    }

    @Test func aStaleSensorIsHeld() {
        let rig = Rig()
        rig.wobble = false
        rig.run(599)
        #expect(rig.supervisor.state == .controlling)
        rig.run(2)
        if case .held(.sensor, _) = rig.supervisor.state {} else { Issue.record("not held for a stale sensor") }
        #expect(rig.mode == 0)
    }

    @Test func anImplausibleSensorIsHeld() {
        let rig = Rig()
        rig.run(5)
        rig.temperature = 0
        rig.run(9)
        #expect(rig.supervisor.state == .controlling)
        rig.run()
        if case .held(.sensor, _) = rig.supervisor.state {} else { Issue.record("not held for an implausible sensor") }
    }

    @Test func aFanThatDoesntFollowIsHeld() {
        let rig = Rig()
        rig.run(5)
        rig.smc.following = 0.3
        rig.run(60)
        #expect(rig.supervisor.state == .controlling)
        rig.run(2)
        if case .held(.fan, _) = rig.supervisor.state {} else { Issue.record("not held for a fan below its target") }
        #expect(rig.mode == 0)
    }

    @Test func sleepAndWake() {
        let rig = Rig()
        rig.run(5)
        rig.supervisor.willSleep(now: rig.now)
        #expect(rig.supervisor.state == .asleep)
        #expect(rig.mode == 0)
        rig.now += 3600
        rig.supervisor.didWake(now: rig.now)
        rig.run(5)
        #expect(rig.supervisor.state == .asleep)
        rig.run(1)
        #expect(rig.supervisor.state == .controlling)
    }

    @Test func stoppingHandsTheFanBackForGood() {
        let rig = Rig()
        rig.run(5)
        rig.supervisor.stop(now: rig.now)
        #expect(rig.supervisor.state == .stopped)
        #expect(rig.mode == 0)
        let writes = rig.smc.writes.count
        rig.run(10)
        #expect(rig.smc.writes.count == writes)
    }

    /// Writes only when the command moved 20 rpm, or arrived where the curve wants it.
    @Test func writesAreSparing() {
        let rig = Rig()
        rig.run(600)
        let writes = rig.smc.writes.count
        rig.run(600)
        #expect(rig.smc.writes.count == writes)
        #expect(writes < 30)
    }

    /// Every write names a fan's mode or target (FakeSMC traps any other).
    @Test func choosingAnotherCurveChangesNothingElse() {
        let rig = Rig()
        rig.run(200)
        rig.choose(.everyday)
        #expect(rig.supervisor.state == .controlling)
        rig.run(200)
        #expect(abs(rig.target! - 37.0 / 100 * 4900) < 1)               // 80 °C on Everyday
    }
}
