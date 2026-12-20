import Foundation
import Testing
@testable import BluezoneCore

/// The guard on the simulated SMC: whatever state the controller is in (alive, dead, hung, crash-looping, missing),
/// a fan in mode 1 that no owner tends goes back to macOS, and a tended one is left alone.
@Suite struct GuardTests {
    /// A fan the dead controller left in mode 1 at its last target, as W4 measured.
    static func left(fans: Int = 1) -> FakeSMC {
        let smc = FakeSMC(fans: fans, mode: 1)
        for index in 0..<fans { smc.set(.fan(index, "Tg"), 4900) }
        return smc
    }

    static func run(_ smc: FakeSMC?, locked: Bool, heartbeat: Double?) -> Guard.Outcome {
        Guard.run(locked: locked, heartbeat: heartbeat, smc: smc, wait: { smc?.pass($0) })
    }

    @Test func aLiveControllerIsLeftAlone() {
        let smc = Self.left()
        #expect(Self.run(smc, locked: true, heartbeat: 1) == .idle)
        #expect(smc.writes.isEmpty)
    }

    /// Dead (killed, crashed, or between the starts of a crash loop) or missing: no one holds the lock.
    @Test(arguments: [nil, 0.5, 3600] as [Double?])
    func aDeadOrMissingControllersFansGoBack(heartbeat: Double?) {
        let smc = Self.left(fans: 2)
        #expect(Self.run(smc, locked: false, heartbeat: heartbeat) == .released)
        #expect(smc.stored("F0Md") == 0 && smc.stored("F1Md") == 0)
    }

    /// Hung: alive, holding the lock, but not ticking for 30 s.
    @Test func aHungControllersFansGoBack() {
        for (age, outcome) in [(29.0, Guard.Outcome.idle), (30, .released)] {
            let smc = Self.left()
            #expect(Self.run(smc, locked: true, heartbeat: age) == outcome)
        }
        #expect(Self.run(Self.left(), locked: true, heartbeat: nil) == .released)
    }

    /// The heartbeat as the controller posts it and the guard reads it, through notifyd: there between beats for as
    /// long as the owner runs, and gone with it.
    @Test func theGuardReadsARunningControllersHeartbeat() throws {
        let name = "\(Paths.heartbeat).test.\(UUID().uuidString)"
        #expect(Heartbeat.age(name) == nil)
        var beat = Heartbeat(name)
        #expect(beat != nil)
        for _ in 0..<3 {
            beat?.post()
            usleep(50_000)
            let age = try #require(Heartbeat.age(name))
            #expect(age >= 0.05 && age < Guard.stale)
            #expect(Self.run(Self.left(), locked: true, heartbeat: age) == .idle)
        }
        beat = nil
        #expect(Heartbeat.age(name) == nil)
    }

    @Test func fansWithMacOSAreOnlyRead() {
        let smc = FakeSMC(fans: 2)
        #expect(Self.run(smc, locked: false, heartbeat: nil) == .idle)
        #expect(smc.writes.isEmpty)
    }

    /// A crash loop: each start may leave the fan in mode 1 for a moment; every run between starts hands it back.
    @Test func aCrashLoopIsReleasedBetweenStarts() {
        let smc = FakeSMC()
        for _ in 0..<5 {
            _ = smc.write("F0Md", byte: 1)                               // a start that took the fan, then crashed
            #expect(Self.run(smc, locked: false, heartbeat: 2) == .released)
            #expect(smc.stored("F0Md") == 0)
        }
    }

    /// The SMC's faults: a mode applied late, writes ignored, a mode that can't be read.
    @Test(arguments: 0..<20)
    func faultsStillEndAtModeZeroOrSaySo(seed: UInt64) {
        let smc = Self.left(fans: 2)
        smc.random = SplitMix(seed: seed)
        smc.modeLag = 0...0.5
        smc.ignored = 0.3
        smc.unreadable = 0.1
        let outcome = Self.run(smc, locked: false, heartbeat: nil)
        smc.pass(5)
        #expect(outcome == .failed || (smc.stored("F0Md") == 0 && smc.stored("F1Md") == 0), "seed \(seed)")
    }

    /// An `FNum` beyond what a key can number (`F10Md` has five characters): no trap anywhere on the way to a
    /// release; every single-digit fan whose mode key exists is handed back, and the count is reported.
    @Test(arguments: [11, 200, 255] as [UInt8])
    func anImplausibleFanCountStillReleases(count: UInt8) {
        let smc = Self.left(fans: 2)
        smc.set("FNum", byte: count)
        #expect(Guard.problem(smc)?.contains("FNum reads \(count)") == true)
        #expect(Self.run(smc, locked: false, heartbeat: nil) == .released)
        #expect(smc.stored("F0Md") == 0 && smc.stored("F1Md") == 0)
        for fan in 0..<2 { smc.set(.fan(fan, "Md"), byte: 1) }
        #expect(Guard.release(smc, wait: { smc.pass($0) }))
        for fan in 0..<2 { smc.set(.fan(fan, "Md"), byte: 1) }
        #expect(FanControl.handBack(smc, wait: { smc.pass($0) }))
        #expect(smc.stored("F0Md") == 0 && smc.stored("F1Md") == 0)
        #expect(smc.modeKey(10) == nil)
    }

    /// A name that isn't four characters is no key: it names none (no trap), and nothing may be written to it.
    @Test func aKeyOfTheWrongLengthNamesNoKey() {
        #expect(SMCKey.fan(10, "Md").code == 0)
        #expect(!SMC.writable(SMCKey.fan(10, "Md")))
        #expect(SMCKey("F0Md").description == "F0Md")
    }

    /// What's wrong, in words, for the log and for uninstall.
    @Test func theProblemIsSaid() {
        let fine = FakeSMC(fans: 2)
        #expect(Guard.problem(fine) == nil)
        let missing = FakeSMC(fans: 2)
        missing.remove("F1Md")
        #expect(Guard.problem(missing)?.contains("fan 2 has no mode key") == true)
        let stuck = Self.left()
        stuck.ignored = 1
        #expect(Guard.problem(stuck)?.contains("fan 1 reads mode 1") == true)
        let blind = FakeSMC()
        blind.remove("FNum")
        #expect(Guard.problem(blind)?.contains("FNum") == true)
    }

    /// The guard's fault, logged at most once an hour while it says the same, and at once when it changes: a fan
    /// that can't be confirmed every 10 s isn't 360 faults an hour.
    @Test func theGuardsFaultIsRateLimited() {
        let path = FileManager.default.temporaryDirectory.appending(path: "fault-\(UUID().uuidString)").path
        defer { unlink(path) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Guard.shouldLog("a", at: start, path: path))
        #expect(!Guard.shouldLog("a", at: start + 10, path: path))
        #expect(!Guard.shouldLog("a", at: start + 3599, path: path))
        #expect(Guard.shouldLog("b", at: start + 3600, path: path))
        #expect(Guard.shouldLog("a", at: start + 3610, path: path))
        #expect(Guard.shouldLog("a", at: start + 7300, path: path))
    }

    /// A fan `FNum` counts whose mode key can't be found can't be verified at 0: a failure, not idle.
    @Test func aFanWithNoModeKeyIsAFailure() {
        let smc = FakeSMC(fans: 2)
        smc.remove("F1Md")
        #expect(Self.run(smc, locked: false, heartbeat: nil) == .failed)
        #expect(!Guard.release(smc, wait: { smc.pass($0) }))
    }

    /// The release the scripts and an unsupported controller fall back on: `true` only when every fan `FNum` counts
    /// reads 0 after it, or `FNum` reads 0.
    @Test func theGuardsReleaseIsTrueOnlyWhenVerified() {
        let held = Self.left(fans: 2)
        #expect(Guard.release(held, wait: { held.pass($0) }))
        #expect(held.stored("F0Md") == 0 && held.stored("F1Md") == 0)
        let none = FakeSMC(fans: 0)
        #expect(Guard.release(none, wait: { none.pass($0) }))
        let unreadable = Self.left()
        unreadable.remove("FNum")
        #expect(!Guard.release(unreadable, wait: { unreadable.pass($0) }))
    }

    /// What the scripts check after a guard that can't confirm its own release: every fan `FNum` counts found and at
    /// mode 0, read without a write.
    @Test func handedBackIsTrueOnlyWhenEveryFanReadsZero() {
        let held = Self.left(fans: 2)
        held.set("F0Md", byte: 0)
        #expect(!Guard.handedBack(held))
        held.set("F1Md", byte: 0)
        #expect(Guard.handedBack(held))
        #expect(held.writes.isEmpty)
        #expect(Guard.handedBack(FakeSMC(fans: 0)))
        let missing = FakeSMC(fans: 2)
        missing.remove("F1Md")
        #expect(!Guard.handedBack(missing))
        let uncounted = FakeSMC()
        uncounted.remove("FNum")
        #expect(!Guard.handedBack(uncounted))
        let unread = FakeSMC()
        unread.unreadableKeys = ["F0Md"]
        #expect(!Guard.handedBack(unread))
    }

    /// `bluezoned release` and the controller's start: a Mac Discovery doesn't support (here, no die temperature)
    /// still has its fans handed back, by `FNum` and the mode keys alone, and the answer says whether it worked.
    @Test func anUnsupportedMacsFansAreStillHandedBack() {
        let smc = FakeSMC(mode: 1, control: nil)
        guard case .unsupported = Discovery.discover(smc) else { Issue.record("supported"); return }
        #expect(FanControl.handBack(smc, wait: { smc.pass($0) }))
        #expect(smc.stored("F0Md") == 0)
        let ignoring = FakeSMC(mode: 1, control: nil)
        ignoring.ignored = 1
        #expect(!FanControl.handBack(ignoring, wait: { ignoring.pass($0) }))
        #expect(!FanControl.handBack(nil, wait: { _ in }))
        let supported = Self.left()
        #expect(FanControl.handBack(supported, wait: { supported.pass($0) }))
        #expect(supported.stored("F0Md") == 0)
    }

    @Test func anSMCThatIgnoresEveryWriteIsAFailure() {
        let smc = Self.left()
        smc.ignored = 1
        #expect(Self.run(smc, locked: false, heartbeat: nil) == .failed)
        #expect(Self.run(nil, locked: false, heartbeat: nil) == .failed)
    }

    /// The lock: held while an owner's file is open, let go when it closes, as when its process ends however it
    /// ends; while the guard holds it, it is the guard's alone.
    @Test func theOwnersLockFollowsTheOwnersLife() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "owners-\(UUID().uuidString)").path
        defer { unlink(path) }
        let owner = try #require(Owners.join(path))
        #expect(Owners.none(path) == nil)
        let second = try #require(Owners.join(path))                      // a controller run by hand beside it
        close(owner)
        #expect(Owners.none(path) == nil)
        close(second)
        let guardian = try #require(Owners.none(path))
        #expect(Owners.none(path) == nil)
        close(guardian)
    }
}
