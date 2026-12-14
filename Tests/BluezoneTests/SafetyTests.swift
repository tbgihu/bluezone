import Foundation
import Testing
@testable import BluezoneCore

/// The safety invariants (DESIGN.md) under injected faults: a mode that applies late, writes accepted but ignored,
/// unreadable fan keys, macOS taking a fan back, a stale or implausible sensor, and an exit at any step.
@MainActor
@Suite struct SafetyTests {
    // MARK: - Writes the SMC applies late

    /// A mode 1 that shows only seconds after the write: taken once it shows, from macOS's speed.
    @Test func aLateModeIsTakenOnceItShows() {
        let smc = FakeSMC()
        smc.modeLag = 2.5...2.5
        let rig = Rig(smc: smc)
        rig.run(2)
        #expect(rig.supervisor.state == .acquiring)
        rig.run(2)
        #expect(rig.supervisor.state == .controlling)
        #expect(smc.fanWrites.filter { $0 == ("F0Md", 1) }.count == 1)
        #expect(smc.fanWrites.first { $0.0 == "F0Tg" }?.1 == 2950)
    }

    /// A mode 1 that doesn't show within 5 s: the try is released, since it may still land, and after 3 tries
    /// macOS keeps the fan. When the writes land later, they are released again.
    @Test func aModeThatShowsTooLateIsReleased() {
        let smc = FakeSMC()
        smc.modeLag = 60...60
        let rig = Rig(smc: smc)
        rig.run(20)
        if case .held(.rejected, _) = rig.supervisor.state {} else { Issue.record("not held: \(rig.supervisor.state)") }
        rig.run(60)
        #expect(rig.supervisor.releaseFailures > 0)
        rig.run(30)
        smc.pass(70)
        #expect(rig.mode == 0)
    }

    /// The coordinator's case: a release the SMC accepts but ignores. Off still says so, and writes mode 0 each tick
    /// until the fan reads 0 for 3 ticks in a row.
    @Test func anIgnoredReleaseIsKeptUpUntilItHolds() {
        let rig = Rig()
        rig.run(5)
        rig.smc.ignored = 1
        rig.choose(.off)
        #expect(rig.supervisor.state == .off)
        #expect(rig.supervisor.unreleased && rig.mode == 1)
        let writes = rig.smc.writes.count
        #expect(rig.run(3).unreleased)
        #expect(rig.smc.writes.count == writes + 3)
        rig.smc.ignored = 0
        rig.run(2)
        #expect(rig.mode == 0 && rig.supervisor.unreleased)
        rig.run(2)
        #expect(!rig.supervisor.unreleased)
        let settled = rig.smc.writes.count
        rig.run(30)
        #expect(rig.smc.writes.count == settled)
    }

    /// A mode 1 that lands after its release (Off chosen while it was on its way): released again at the next tick.
    @Test func aModeThatLandsAfterItsReleaseIsReleasedAgain() {
        let rig = Rig()
        rig.run(5)
        rig.choose(.off)
        rig.smc.set("F0Md", byte: 1)                                     // the late mode 1 lands
        #expect(rig.run().unreleased)
        #expect(rig.mode == 0 && rig.supervisor.releaseFailures == 1)
        rig.run(3)
        #expect(!rig.supervisor.unreleased)
    }

    /// Exiting moments after asking for the fans: the release waits until a mode 1 on its way has landed.
    @Test func stoppingWaitsOutAModeOnItsWay() {
        let smc = FakeSMC()
        smc.modeLag = 4...4
        let rig = Rig(smc: smc)
        rig.run(1)
        rig.supervisor.stop(now: rig.now)
        smc.pass(30)
        #expect(rig.mode == 0)
    }

    // MARK: - The limit

    /// Whatever the curve says: a custom curve that never speeds the fan up still gives a hot chip the whole fan,
    /// at the ramp's pace, and a cool one its quiet.
    @Test func aHotChipAlwaysGetsTheFan() {
        let rig = Rig()
        rig.smc.macOSTarget = 1000
        var config = rig.supervisor.config
        (config.preset, config.custom) = (.custom, ControllerTests.quietest)
        rig.supervisor.apply(config, now: rig.now)
        rig.temperature = 65
        rig.run(60)
        #expect(rig.target == 1000)
        var last = rig.target!
        rig.temperature = 100
        for _ in 0..<12 {
            rig.run()
            #expect(rig.target! - last <= 0.16 * 4900 + 1)
            last = rig.target!
        }
        #expect(rig.target == 4900)
    }

    /// A takeover that can read neither the fan's target nor its speed starts at the fan's maximum: nothing says
    /// macOS ran it any slower.
    @Test func aTakeoverReadingNoSpeedStartsAtTheMaximum() {
        let smc = FakeSMC()
        smc.unreadableKeys = ["F0Tg", "F0Ac"]
        let rig = Rig(smc: smc)
        rig.run(3)
        #expect(smc.fanWrites.first { $0.0 == "F0Tg" }?.1 == 4900)
    }

    // MARK: - Random faults, random events

    /// Any run, any faults, stopped at any step: while held, a fan is below the limit for no longer than the ramp
    /// takes to get there; while macOS should have the fans, none stays off mode 0
    /// for more than 15 ticks (modes here take up to 8 s to apply); and at the end every fan is at mode 0, or the
    /// supervisor says it isn't, whenever modes apply within `FanControl.settle`.
    @Test(arguments: 0..<60)
    func randomRunsEndWithMacOS(seed: UInt64) {
        var random = SplitMix(seed: seed)
        let smc = FakeSMC(fans: 1 + random.pick(2))
        let fans = Rig.fans(smc)
        // A fan check passed, passed under another macOS (it runs by itself), or never run.
        let older = FanCheck.Record(passed: FanCheck.Key(model: Rig.key.model, system: "98Z9"))
        let rig = Rig(smc: smc, record: [Rig.passed, Rig.passed, older, FanCheck.Record()][random.pick(4)])
        var config = rig.supervisor.config
        config.custom = ControllerTests.quietest
        rig.supervisor.apply(config, now: rig.now)
        smc.random = SplitMix(seed: seed &+ 1000)
        let lag = random.uniform(0...8)
        smc.modeLag = 0...lag
        smc.unreadable = random.uniform(0...0.05)
        smc.flipBack = random.uniform(0...0.01)
        let ignored = random.chance(0.5) ? random.uniform(0...0.1) : 0
        smc.ignored = ignored
        var below = fans.map { _ in 0 }
        var astray = fans.map { _ in 0 }
        for _ in 0..<(1 + random.pick(600)) {
            switch random.pick(100) {
            case 0: rig.choose([.off, .sustained, .everyday, .custom][random.pick(4)])
            case 1: rig.supervisor.willSleep(now: rig.now)
            case 2: rig.supervisor.didWake(now: rig.now)
            case 3: rig.wobble.toggle()
            case 5: _ = rig.supervisor.startCheck(now: rig.now)
            case 6: rig.supervisor.cancelCheck(now: rig.now)
            case 4: rig.temperature = [0, 200, Double.nan][random.pick(3)]
            default: rig.temperature = min(112, max(40, rig.temperature.isFinite ? rig.temperature : 70) + random.uniform(-2...2))
            }
            let (before, writes, checking) = (rig.supervisor.proven, smc.writes.count, rig.supervisor.state == .checking)
            let tick = rig.run()
            if !before, !checking {
                #expect(!smc.writes[writes...].contains { $0.bytes == [1] }, "seed \(seed): a fan taken without a pass")
            }
            #expect(tick.state != .controlling || rig.supervisor.proven, "seed \(seed): controlling without a pass")
            for fan in fans {
                astray[fan.index] = !tick.state.mayHoldFans && smc.stored(fan.mode) != 0 ? astray[fan.index] + 1 : 0
                #expect(astray[fan.index] <= 15, "seed \(seed): fan \(fan.index) off mode 0 for 15 ticks")
            }
            guard ignored == 0, tick.state == .controlling, let temperature = rig.supervisor.temperature else {
                below = fans.map { _ in 0 }
                continue
            }
            for fan in fans {
                let limit = fan.clamp(Curve.limit.percent(at: temperature) / 100 * fan.maximum)
                let low = smc.stored(fan.mode) == 1 && smc.value(fan.targetKey)! < limit - Supervisor.writeStep
                below[fan.index] = low ? below[fan.index] + 1 : 0
                #expect(below[fan.index] <= 5, "seed \(seed): fan \(fan.index) below the limit for 6 ticks")
            }
        }
        rig.supervisor.stop(now: rig.now)
        smc.pass(10)
        #expect(lag >= FanControl.settle || fans.allSatisfy { smc.stored($0.mode) == 0 } || rig.supervisor.unreleased, "seed \(seed)")
    }
}

extension Rig {
    static func fans(_ smc: FakeSMC) -> [Fan] {
        guard case .supported(let machine) = Discovery.discover(smc) else { return [] }
        return machine.fans
    }
}
