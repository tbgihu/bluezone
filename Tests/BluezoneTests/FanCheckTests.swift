import Foundation
import Testing
@testable import BluezoneCore

/// The fan check on simulated hardware, through the supervisor that runs it: what passes, what fails, what tells
/// nothing, and that no fan is ever taken without a pass.
@MainActor
@Suite struct FanCheckTests {
    static let never = FanCheck.Record()
    /// Passed on this Mac under an earlier macOS.
    static let older = FanCheck.Record(passed: FanCheck.Key(model: "Mac99,1", system: "98Z9"))

    /// A check asked for, run until it ends (or `seconds` pass).
    static func checked(_ smc: FakeSMC = FakeSMC(), preset: Preset = .off, record: FanCheck.Record = never,
                        seconds: Int = 200) -> Rig {
        let rig = Rig(smc: smc, preset: preset, record: record)
        rig.run(3)
        #expect(rig.supervisor.startCheck(now: rig.now) == nil)
        for _ in 0..<seconds where rig.supervisor.state == .checking { rig.run() }
        return rig
    }

    /// Runs a check until `done` (or it ends, or 200 s pass); whether `done` came.
    @discardableResult
    static func run(_ rig: Rig, until done: () -> Bool) -> Bool {
        for _ in 0..<200 where !done() && rig.supervisor.state == .checking { rig.run() }
        return done()
    }

    @Test(arguments: 1...3)
    func aMacThatWorksPasses(fans: Int) {
        let smc = FakeSMC(fans: fans)
        smc.modeLag = 0...2
        let rig = Rig(smc: smc, preset: .off, record: Self.never)
        #expect(rig.supervisor.checkStatus == CheckStatus(state: .needed))
        _ = rig.supervisor.startCheck(now: rig.now)
        var steps: [String] = []
        var progress = 0.0
        var seconds = 0
        while rig.supervisor.state == .checking, seconds < 200 {
            let status = rig.supervisor.checkStatus
            #expect(status.state == .running && status.progress! >= progress - 0.2 && status.progress! <= 1)
            progress = status.progress!
            if steps.last != status.step { steps.append(status.step!) }
            rig.run()
            seconds += 1
        }
        #expect(rig.supervisor.checkStatus == CheckStatus(state: .passed), "\(rig.supervisor.checkStatus)")
        #expect(rig.supervisor.record == Rig.passed)
        #expect(rig.supervisor.state == .off)
        #expect(seconds <= 10 + 18 * fans, "\(seconds) s")
        #expect(steps.count == 5 * fans)
        #expect((0..<fans).allSatisfy { smc.stored(.fan($0, "Md")) == 0 })
        // It only ever raised a fan, one at a time, to a speed macOS doesn't set itself.
        let targets = smc.fanWrites.filter { $0.0.hasSuffix("Tg") }
        #expect(targets.count == fans && targets.allSatisfy { $0.1 == 3550.5 })
    }

    @Test func aPassIsOnlyForThisCheckThisMacAndThisMacOS() {
        for key in [FanCheck.Key(check: FanCheck.version + 1, model: "Mac99,1", system: "99A1"),
                    FanCheck.Key(check: FanCheck.version - 1, model: "Mac99,1", system: "99A1"),
                    FanCheck.Key(model: "Mac99,2", system: "99A1"), FanCheck.Key(model: "Mac99,1", system: "99A2")] {
            let rig = Rig(preset: .off, record: FanCheck.Record(passed: key))
            #expect(!rig.supervisor.proven && rig.supervisor.checkStatus.state == .needed)
        }
        #expect(Rig(preset: .off).supervisor.proven)
    }

    /// The invariant: a preset chosen without a pass leaves the fan to macOS, whatever else happens.
    @Test func withoutAPassNoPresetTakesAFan() {
        let rig = Rig(preset: .sustained, record: Self.never)
        rig.run(4000)
        #expect(rig.supervisor.state == .held(.check, until: nil))
        rig.choose(.everyday)
        rig.run(10)
        rig.supervisor.willSleep(now: rig.now)
        rig.supervisor.didWake(now: rig.now)
        rig.run(60)
        rig.choose(.off)
        rig.choose(.sustained)
        rig.run(60)
        #expect(rig.supervisor.state == .held(.check, until: nil))
        #expect(rig.smc.fanWrites.allSatisfy { $0.0 == "F0Md" && $0.1 == 0 })
    }

    /// The first use: a preset chosen, the check asked for, and the fans taken once it passed.
    @Test func afterAPassThePresetChosenTakesTheFans() {
        let rig = Self.checked(preset: .sustained)
        #expect(rig.supervisor.checkStatus.state == .passed)
        rig.run(2)
        #expect(rig.supervisor.state == .controlling)
    }

    @Test func aPresetChosenDuringTheCheckIsFollowedAfterIt() {
        let rig = Rig(preset: .off, record: Self.never)
        _ = rig.supervisor.startCheck(now: rig.now)
        rig.run(3)
        rig.choose(.everyday)
        #expect(rig.supervisor.state == .checking)
        rig.run(40)
        #expect(rig.supervisor.state == .controlling)
    }

    /// A macOS update on a Mac no one looks at: the check runs by itself, and the preset goes on.
    @Test func afterAMacOSUpdateItRunsByItself() {
        let rig = Rig(preset: .sustained, record: Self.older)
        rig.run()
        #expect(rig.supervisor.state == .checking)
        rig.run(40)
        #expect(rig.supervisor.state == .controlling)
        #expect(rig.supervisor.record == Rig.passed)
        // With Off chosen there's nothing to check for.
        let off = Rig(preset: .off, record: Self.older)
        off.run(60)
        #expect(off.supervisor.state == .off && off.smc.fanWrites.count == 1)
    }

    /// One that fails by itself: macOS keeps the fan, the owner is told once, and it isn't tried again and again.
    @Test func aFailureByItselfIsToldAndNotRepeated() {
        let smc = FakeSMC()
        smc.ignored = 1
        let rig = Rig(smc: smc, preset: .sustained, record: Self.older)
        rig.run(60)
        #expect(rig.supervisor.state == .held(.check, until: nil))
        #expect(rig.supervisor.checkStatus.state == .failed && rig.supervisor.checkStatus.notice != nil)
        rig.supervisor.toldOfCheck()
        #expect(rig.supervisor.checkStatus.state == .failed && rig.supervisor.checkStatus.notice == nil)
        smc.ignored = 0
        rig.run(5000)
        #expect(rig.supervisor.state == .held(.check, until: nil))
        // The next macOS is another chance, also after a restart.
        let saved = try! JSONDecoder().decode(FanCheck.Record.self, from: JSONEncoder().encode(rig.supervisor.record))
        #expect(saved == rig.supervisor.record)
        #expect(!saved.mayRepeat(for: Rig.key) && saved.mayRepeat(for: FanCheck.Key(model: "Mac99,1", system: "99B1")))
        // And the owner can ask for another now.
        #expect(rig.supervisor.startCheck(now: rig.now) == nil)
        rig.run(40)
        #expect(rig.supervisor.state == .controlling)
    }

    /// One that can't tell by itself is tried again after a while.
    @Test func anInconclusiveCheckByItselfIsRepeated() {
        let smc = FakeSMC()
        smc.macOSTarget = 4800
        let rig = Rig(smc: smc, preset: .sustained, record: Self.older)
        rig.run(130)
        guard case .held(.check, .some) = rig.supervisor.state else { Issue.record("\(rig.supervisor.state)"); return }
        #expect(rig.supervisor.checkStatus.state == .inconclusive && rig.supervisor.checkStatus.notice == nil)
        smc.macOSTarget = 2000
        rig.run(120)
        #expect(rig.supervisor.state == .controlling)
    }

    /// Each way a Mac can be one Bluezone mustn't drive, the words for it, and the fan back with macOS.
    @Test func whatFailsIsNamed() {
        func failure(_ words: String, fans: Int = 1, _ fault: (FakeSMC) -> Void) {
            let smc = FakeSMC(fans: fans)
            fault(smc)
            let rig = Self.checked(smc)
            let status = rig.supervisor.checkStatus
            #expect(status.state == .failed && status.reason?.contains(words) == true, "\(words): \(status)")
            #expect(status.notice == nil)                                  // asked for, so the window shows it
            #expect(!rig.supervisor.proven && rig.supervisor.state == .off)
        }
        failure("didn’t accept Bluezone’s control") { $0.ignored = 1 }
        failure("refused Bluezone’s control") { $0.refuse["F0Md"] = 0x82 }
        failure("refused the speed") { $0.refuse["F0Tg"] = 0x82 }
        failure("didn’t speed up") { $0.following = 0; $0.set("F0Ac", 0) }
        failure("macOS didn’t set the fan’s speed again") { $0.macOSSets = false }
        failure("can’t be read") { $0.unreadableKeys = ["F0Ac"] }
        failure("Fan 2 refused", fans: 2) { $0.refuse["F1Md"] = 0x82 }
    }

    /// A fan that doesn't come back to mode 0: failed, reported, and mode 0 kept up.
    @Test func aFanThatDoesntGoBackFails() {
        let smc = FakeSMC()
        let rig = Rig(smc: smc, preset: .off, record: Self.never)
        _ = rig.supervisor.startCheck(now: rig.now)
        while rig.target != 3550.5 { rig.run() }
        smc.ignored = 1
        rig.run(30)
        #expect(rig.supervisor.checkStatus.reason?.contains("didn’t go back to macOS") == true)
        #expect(rig.supervisor.unreleased && rig.mode == 1)
        smc.ignored = 0
        rig.run(5)
        #expect(!rig.supervisor.unreleased && rig.mode == 0)
    }

    /// Nothing proven either way isn't a failure: macOS near the maximum, or something else on the fan.
    @Test func whatTellsNothingIsInconclusive() {
        let busy = FakeSMC()
        busy.macOSTarget = 4700
        #expect(Self.checked(busy).supervisor.checkStatus.reason?.contains("close to its maximum") == true)
        #expect(!busy.fanWrites.contains { $0.1 == 1 })

        let rig = Rig(preset: .off, record: Self.never)
        rig.run(200)
        rig.smc.set("F0Md", byte: 1)                                       // another fan app
        rig.run()
        _ = rig.supervisor.startCheck(now: rig.now)
        rig.smc.set("F0Md", byte: 1)
        rig.run(12)
        #expect(rig.supervisor.checkStatus.state == .inconclusive)

        let taken = Rig(preset: .off, record: Self.never)
        _ = taken.supervisor.startCheck(now: taken.now)
        while taken.target != 3550.5 { taken.run() }
        taken.smc.set("F0Md", byte: 0)
        taken.run()
        #expect(taken.supervisor.checkStatus.state == .inconclusive && taken.supervisor.record == Self.never)
    }

    /// Off, sleep and SIGTERM at any moment of the check: the fan goes back as from any other state, and it counts
    /// as neither passed nor failed.
    @Test(arguments: 0..<14)
    func interruptedItHandsTheFanBack(after seconds: Int) {
        for way in 0..<3 {
            let smc = FakeSMC()
            smc.modeLag = 1...3
            let rig = Rig(smc: smc, preset: .sustained, record: Self.never)
            _ = rig.supervisor.startCheck(now: rig.now)
            rig.run(max(seconds, 1))
            guard rig.supervisor.state == .checking else { continue }
            switch way {
            case 0:
                rig.supervisor.cancelCheck(now: rig.now)
                rig.choose(.off)
                #expect(rig.supervisor.state == .off)
                rig.run(10)
            case 1:
                rig.supervisor.willSleep(now: rig.now)
                #expect(rig.supervisor.state == .asleep)
                smc.pass(20)
            default:
                rig.supervisor.stop(now: rig.now)
                smc.pass(20)
            }
            #expect(rig.mode == 0, "way \(way) after \(seconds) s")
            #expect(rig.supervisor.checkStatus.state == .inconclusive && rig.supervisor.record == Self.never)
        }
    }

    /// Asked for while Bluezone controls the fan: macOS gets it first, and must set a target of its own before the
    /// check starts from it.
    @Test func whileControllingItStartsFromMacOS() {
        let rig = Rig()
        rig.temperature = 95
        rig.run(30)
        #expect(rig.target == 4900)
        _ = rig.supervisor.startCheck(now: rig.now)
        #expect(rig.mode == 0)
        for _ in 0..<60 where rig.supervisor.state == .checking { rig.run() }
        #expect(rig.supervisor.checkStatus.state == .passed)
        rig.run(2)
        #expect(rig.supervisor.state == .controlling)
        #expect(rig.smc.fanWrites.contains { $0.1 == 3550.5 })
    }

    /// Settings that couldn't be read, and a crash loop, still hold the fans after a pass.
    @Test func aHoldThatMattersOutlastsTheCheck() {
        let config = Rig(preset: nil, record: Self.never)
        _ = config.supervisor.startCheck(now: config.now)
        config.run(60)
        #expect(config.supervisor.proven && config.supervisor.state == .held(.config, until: nil))
        let loop = Rig(crashLoop: true)
        _ = loop.supervisor.startCheck(now: loop.now)
        while loop.supervisor.state == .checking { loop.run() }
        if case .held(.crashloop, _) = loop.supervisor.state {} else { Issue.record("\(loop.supervisor.state)") }
    }

    // MARK: - What a check must not get wrong

    /// The watchdog aborts a controller whose tick takes 10 s: no tick of a check does, whatever the SMC ignores.
    @Test func noTickOutlastsTheWatchdog() {
        for seconds in 1...25 {
            let smc = FakeSMC()
            let rig = Rig(smc: smc, preset: .sustained, record: Self.older)
            rig.run(seconds)
            smc.ignored = 1
            for _ in 0..<40 {
                let before = smc.clock
                rig.run()
                #expect(smc.clock - before - 1 < 8, "ignored from \(seconds) s on")
            }
        }
    }

    /// Killed at any second of a check, its record as saved then: a pass it might have disproved no longer counts,
    /// and a Mac that had passed is checked again by itself, so it isn't left without its preset.
    @Test func aCheckCutShortLeavesNoPass() {
        for seconds in 1..<30 {
            let rig = Rig(record: Rig.passed)
            rig.run(5)
            _ = rig.supervisor.startCheck(now: rig.now)
            rig.run(seconds)
            guard rig.supervisor.state == .checking else { continue }
            let next = Rig(smc: rig.smc, record: rig.supervisor.record)
            #expect(!next.supervisor.proven && next.supervisor.state == .acquiring, "killed after \(seconds) s")
            next.run()
            #expect(next.supervisor.state == .checking)
            next.run(40)
            #expect(next.supervisor.state == .controlling && next.supervisor.record == Rig.passed)
        }
    }

    /// One that ends the controller every time isn't started by itself for ever: the third was the last.
    @Test func aCheckThatKeepsDyingWaitsForTheOwner() {
        var record = Rig.passed
        for _ in 0..<3 {
            let rig = Rig(record: record)
            if rig.supervisor.proven { _ = rig.supervisor.startCheck(now: rig.now) }
            rig.run()
            #expect(Self.run(rig) { rig.mode == 1 })
            record = rig.supervisor.record
        }
        let rig = Rig(record: record)
        rig.run(4000)
        // The owner isn't left to find out: a reason in the window, and one notification, also after a restart.
        #expect(rig.supervisor.state == .held(.check, until: nil))
        #expect(rig.supervisor.checkStatus.state == .inconclusive)
        #expect(rig.supervisor.checkStatus.reason?.contains("3 checks were cut short") == true)
        #expect(rig.supervisor.checkStatus.notice != nil && Rig(record: rig.supervisor.record).supervisor.checkStatus.notice != nil)
        #expect(Rig(preset: .off, record: record).supervisor.checkStatus.notice == nil)
        rig.supervisor.toldOfCheck()
        #expect(rig.supervisor.checkStatus.notice == nil && Rig(record: rig.supervisor.record).supervisor.checkStatus.notice == nil)
        _ = rig.supervisor.startCheck(now: rig.now)
        rig.run(40)
        #expect(rig.supervisor.state == .controlling)
    }

    /// Off, sleep or an update during a check of a Mac that had passed: it disproved nothing, so the pass stands.
    @Test func aCheckInterruptedLeavesThePassItHad() {
        for way in 0..<3 {
            let rig = Rig(preset: .off)
            _ = rig.supervisor.startCheck(now: rig.now)
            #expect(Self.run(rig) { rig.mode == 1 })
            switch way {
            case 0: rig.supervisor.cancelCheck(now: rig.now)
            case 1: rig.supervisor.willSleep(now: rig.now)
            default: rig.supervisor.stop(now: rig.now)
            }
            #expect(rig.supervisor.record == Rig.passed)
        }
    }

    /// Nor does it stand when the check had a warning already: macOS without a target of its own for 10 s, or the fan
    /// taken the second time for it.
    @Test(arguments: 0..<3)
    func aCheckInterruptedWithAWarningKeepsIt(way: Int) {
        for seconds in [12, 40, 64, 70] {
            let rig = Rig()
            rig.run(5)
            rig.smc.macOSSets = false
            _ = rig.supervisor.startCheck(now: rig.now)
            #expect(Self.run(rig) { rig.mode == 1 })
            #expect(Self.run(rig) { rig.mode == 0 })
            rig.run(seconds)
            #expect(rig.supervisor.state == .checking)
            let writes = rig.smc.fanWrites.count
            switch way {
            case 0: rig.supervisor.cancelCheck(now: rig.now); rig.choose(.off)
            case 1: rig.supervisor.willSleep(now: rig.now)
            default: rig.supervisor.stop(now: rig.now)
            }
            #expect(!rig.supervisor.proven)
            #expect(rig.supervisor.checkStatus.reason?.contains("macOS hadn’t set the fan’s speed again") == true)
            // It hands the fan back and writes nothing else.
            #expect(rig.smc.fanWrites[writes...].allSatisfy { $0.0 == "F0Md" && $0.1 == 0 })
            // The next start checks again by itself instead of taking the fan on the old pass.
            #expect(Rig(smc: rig.smc, record: rig.supervisor.record).supervisor.record.mayRepeat(for: Rig.key))
        }
    }

    /// Killed as the second take ended, the fan stands at its maximum. The next check finds no room there, which
    /// tells nothing, and so doesn't bring back the pass.
    @Test func aCheckThatTellsNothingKeepsTheWarningBeforeIt() {
        let rig = Rig()
        rig.smc.macOSSets = false
        _ = rig.supervisor.startCheck(now: rig.now)
        #expect(Self.run(rig) { rig.target == 4900 && rig.mode == 0 })
        let next = Rig(smc: rig.smc, record: rig.supervisor.record)
        next.run(140)
        guard case .held(.check, .some) = next.supervisor.state else { Issue.record("\(next.supervisor.state)"); return }
        #expect(!next.supervisor.proven && next.supervisor.checkStatus.state == .inconclusive)
    }

    /// Off during a check on a Mac that had passed, with an SMC that ignores mode 0: one release, not two, which would
    /// outlast the watchdog.
    @Test func offDuringACheckReleasesOnce() {
        let rig = Rig()
        rig.run(5)
        _ = rig.supervisor.startCheck(now: rig.now)
        #expect(Self.run(rig) { rig.mode == 1 })
        rig.smc.ignored = 1
        let before = rig.smc.clock
        rig.supervisor.cancelCheck(now: rig.now)
        rig.choose(.off)
        #expect(rig.smc.clock - before < 8)
        #expect(rig.supervisor.state == .off && rig.supervisor.unreleased)
    }

    /// Disproved under one macOS, failed under the next, then back on the first: the pass it had there is gone.
    @Test func aDisprovedPassDoesntComeBack() {
        let rig = Rig()
        rig.smc.refuse["F0Md"] = 0x82
        _ = rig.supervisor.startCheck(now: rig.now)
        Self.run(rig) { false }
        #expect(rig.supervisor.checkStatus.state == .failed)
        var record = rig.supervisor.record
        record.failed?.key = FanCheck.Key(model: "Mac99,1", system: "99B1")
        #expect(!record.proves(Rig.key) && record.mayRepeat(for: Rig.key))
    }

    /// A saved record that has both a pass and a failure for this key: the failure counts.
    @Test func aFailureOutweighsAPassForTheSameKey() {
        let failure = FanCheck.Failure(key: Rig.key, step: "", reason: "", report: "", untold: false)
        let record = FanCheck.Record(passed: Rig.key, failed: failure)
        #expect(!record.proves(Rig.key) && !record.mayRepeat(for: Rig.key))
    }

    /// macOS never sets the fan again, on an idle Mac: the check's own speed would be what cools it from then on. The
    /// fan is left at its maximum instead, at mode 0, and the reason says so.
    @Test func aFanMacOSDoesntSetAgainIsLeftAtFullSpeed() {
        let smc = FakeSMC()
        smc.macOSTarget = 1000
        smc.set("F0Tg", 1000)
        smc.set("F0Ac", 1000)
        smc.macOSSets = false
        let rig = Self.checked(smc)
        let status = rig.supervisor.checkStatus
        #expect(status.state == .failed && status.step == "Waiting for macOS to set the fan’s speed")
        #expect(status.reason?.contains("runs at full speed until the Mac restarts") == true, "\(status.reason ?? "")")
        #expect(rig.mode == 0 && rig.target == 4900 && smc.value("F0Ac") == 4900)
    }

    /// Nor does the reason claim it where the fan couldn't be taken again.
    @Test func aFanThatCantBeTakenAgainIsntSaidToRunFast() {
        let smc = FakeSMC()
        smc.macOSSets = false
        let rig = Rig(smc: smc, preset: .off, record: Self.never)
        _ = rig.supervisor.startCheck(now: rig.now)
        #expect(Self.run(rig) { rig.mode == 0 && smc.value("F0Tg")! > 3500 })
        smc.refuse["F0Tg"] = 0x82
        Self.run(rig) { false }
        let status = rig.supervisor.checkStatus
        #expect(status.state == .failed && status.reason?.contains("macOS didn’t set") == true)
        #expect(status.reason?.contains("full speed") == false)
        #expect(rig.mode == 0)
    }

    /// macOS's own speed may be the very one Bluezone had the fan at, its usual 2,950 rpm say.
    @Test func macOSMayWantTheSpeedBluezoneLeft() {
        let rig = Rig()
        rig.run(60)
        rig.smc.macOSTarget = rig.target!
        _ = rig.supervisor.startCheck(now: rig.now)
        Self.run(rig) { false }
        #expect(rig.supervisor.checkStatus == CheckStatus(state: .passed), "\(rig.supervisor.checkStatus)")
    }

    /// A target of macOS's right beside the one the check wrote is told apart from it, whether the SMC keeps the half
    /// rpm or rounds it, and even one exactly the same is.
    @Test func macOSMayWantNearlyTheCheckSpeed() {
        for fractions in [true, false] {
            for target in [3549.0, 3550, 3550.5, 3551, 3552] {
                let smc = FakeSMC()
                smc.fractions = fractions
                let rig = Rig(smc: smc, preset: .off, record: Self.never)
                _ = rig.supervisor.startCheck(now: rig.now)
                #expect(Self.run(rig) { rig.mode == 1 })
                smc.macOSTarget = target
                Self.run(rig) { false }
                #expect(rig.supervisor.checkStatus.state == .passed, "\(target), fractions \(fractions): \(rig.supervisor.checkStatus)")
            }
        }
    }

    /// After a failure on a Mac that had passed, the next macOS is another chance, taken by itself.
    @Test func aFailureAfterAPassIsRetriedUnderTheNextMacOS() {
        let rig = Rig()
        rig.run(5)
        _ = rig.supervisor.startCheck(now: rig.now)
        #expect(Self.run(rig) { rig.mode == 1 })
        rig.smc.ignored = 1
        Self.run(rig) { false }
        #expect(rig.supervisor.checkStatus.state == .failed && !rig.supervisor.proven)
        rig.smc.ignored = 0
        rig.run(4000)
        #expect(rig.supervisor.state == .held(.check, until: nil))
        let saved = rig.supervisor.record
        #expect(!saved.mayRepeat(for: Rig.key))
        #expect(saved.mayRepeat(for: FanCheck.Key(model: "Mac99,1", system: "99B1")))
    }

    /// One odd reading proves nothing: a target that reads 0 once isn't macOS's, a speed that jumps once isn't a fan
    /// that follows.
    @Test func oneReadingIsntEnough() {
        let unset = FakeSMC()
        unset.macOSSets = false
        let resumes = Rig(smc: unset, preset: .off, record: Self.never)
        _ = resumes.supervisor.startCheck(now: resumes.now)
        #expect(Self.run(resumes) { resumes.mode == 0 && resumes.target == 3550.5 })
        resumes.run(6)
        for _ in 0..<2 {
            unset.set("F0Tg", 0)
            resumes.run()
            unset.set("F0Tg", 3550.5)
            resumes.run(3)
        }
        #expect(resumes.supervisor.state == .checking)

        let stuck = FakeSMC()
        let follows = Rig(smc: stuck, preset: .off, record: Self.never)
        _ = follows.supervisor.startCheck(now: follows.now)
        #expect(Self.run(follows) { follows.mode == 1 })
        stuck.following = 0.8
        follows.run(2)
        for _ in 0..<4 {
            stuck.set("F0Ac", 3550)
            follows.run(4)
        }
        #expect(follows.mode == 1, "released as if it had followed")
        follows.run(20)
        #expect(follows.supervisor.checkStatus.reason?.contains("didn’t speed up") == true)
    }

    /// A worn fan runs some percent under its target, or over it: it still follows. So does one macOS had at rest.
    @Test(arguments: [0.9, 0.94, 1.06])
    func aFanThatRunsOffItsTargetFollows(following: Double) {
        for target in [0.0, 1000, 2950, 4000] {
            let smc = FakeSMC()
            smc.following = following
            smc.macOSTarget = target
            smc.advance()
            let rig = Self.checked(smc)
            #expect(rig.supervisor.checkStatus.state == .passed, "\(target) rpm: \(rig.supervisor.checkStatus)")
        }
    }

    /// Asked for with the fan at its maximum: macOS brings it down by some 26 rpm a second, and the check waits for
    /// the room it needs, but not for ever.
    @Test func itWaitsForRoom() {
        let rig = Rig()
        rig.temperature = 95
        rig.run(60)
        #expect(rig.target == 4900)
        _ = rig.supervisor.startCheck(now: rig.now)
        var target = 4900.0
        Self.run(rig) {
            target = max(2950, target - 26)
            rig.smc.macOSTarget = target
            return false
        }
        #expect(rig.supervisor.checkStatus == CheckStatus(state: .passed), "\(rig.supervisor.checkStatus)")

        let busy = FakeSMC()
        busy.macOSTarget = 4800
        let waits = Rig(smc: busy, preset: .off, record: Self.never)
        _ = waits.supervisor.startCheck(now: waits.now)
        waits.run(180)
        #expect(waits.supervisor.checkStatus.state == .inconclusive && !busy.fanWrites.contains { $0.1 == 1 })
    }

    /// A crash loop's hold goes on after a check and a sleep, together or alone.
    @Test func sleepDoesntEndACrashLoopsHold() {
        for checks in [true, false] {
            let rig = Rig(crashLoop: true)
            if checks { _ = rig.supervisor.startCheck(now: rig.now) }
            rig.run(3)
            rig.supervisor.willSleep(now: rig.now)
            #expect(rig.supervisor.state == .asleep)
            rig.supervisor.didWake(now: rig.now)
            rig.run(10)
            if case .held(.crashloop, _) = rig.supervisor.state {} else { Issue.record("\(rig.supervisor.state)") }
            rig.run(60)
            #expect(rig.supervisor.state == .controlling)
        }
    }

    /// A hold that ran out while the Mac slept ends 5 s after it wakes, not at once; and a wake that is followed by
    /// another sleep starts the 5 s again.
    @Test func aHoldWaitsOutTheWake() {
        let smc = FakeSMC()
        smc.macOSTarget = 4800
        let rig = Rig(smc: smc, record: Self.older)
        rig.run(130)
        guard case .held(.check, .some) = rig.supervisor.state else { Issue.record("\(rig.supervisor.state)"); return }
        for _ in 0..<2 {
            rig.supervisor.willSleep(now: rig.now)
            rig.now += 3600
            rig.supervisor.didWake(now: rig.now)
            rig.run(3)
            #expect(rig.supervisor.state == .asleep)
        }
        rig.run(4)
        #expect(rig.supervisor.state == .checking)
    }

    /// A failed check's report has what a bug report needs, and nothing that names the Mac or its owner.
    @Test func theReportSaysWhatHappened() throws {
        let smc = FakeSMC()
        smc.macOSSets = false
        let report = try #require(Self.checked(smc).supervisor.checkStatus.report)
        for words in ["Bluezone fan check \(FanCheck.version): failed", "Bluezone 9.9", "Mac99,1, macOS 99.1 (99A1)",
                      "F0Md  ui8", "TCMz  flt", "F0Md = 1", "F0Tg = 3550.5", "F0Md = 0", "mode 1, target 3550.5, actual 3550.5"] {
            #expect(report.contains(words), "\(words)")
        }
        for name in [NSUserName(), ProcessInfo.processInfo.hostName, "/Users", "/Library"] { #expect(!report.contains(name)) }
    }
}
