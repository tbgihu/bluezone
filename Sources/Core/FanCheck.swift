import Foundation

/// The fan check: proves on this Mac, under this macOS, that its fans take Bluezone's commands and that macOS takes
/// them back, before Bluezone may hold one (`Supervisor`). Each fan in turn:
///
/// 1. It must be macOS's, with room above the speed macOS runs it at.
/// 2. Mode 1, which must read back within `FanControl.settle`.
/// 3. A target above macOS's; it must read back, and the speed must follow it.
/// 4. Mode 0, which must read back.
/// 5. macOS must set a target other than the one Bluezone left, within a minute. If it doesn't, the fan is taken once
///    more and left at its maximum, as nothing else would speed it up when the Mac gets hot.
///
/// What steps 3 to 5 wait for must show for `proof` ticks in a row.
///
/// It is stepped by the controller's tick and never waits, so everything else (the heartbeat, Off, sleep, SIGTERM)
/// works as it does while Bluezone controls. It only ever raises a fan, and goes on as soon as a step is proven. Time
/// is counted in ticks, so a change of the clock means nothing to it.
public struct FanCheck {
    /// Raised whenever the steps change: a pass of an older check is no pass.
    public static let version = 2

    /// What a pass is good for.
    public struct Key: Codable, Equatable, Sendable {
        public var check: Int
        public var model: String
        /// macOS's build, "26C5044".
        public var system: String

        public init(check: Int = FanCheck.version, model: String, system: String) {
            self.check = check
            self.model = model
            self.system = system
        }
    }

    /// What the checks so far found, kept in `check.json`.
    public struct Record: Codable, Equatable, Sendable {
        /// What the last pass was for.
        public var passed: Key?
        public var failed: Failure?
        /// The checks begun since one last ended, `nil` for none: saved before a fan is taken, so a controller that
        /// dies during a check finds no pass that the check was about to disprove. One that ended without a result
        /// counts only if it had found a reason to doubt (`FanCheck.doubtful`).
        public var begun: Int?
        /// Whether the owner was told that the checks begun are too many to go on with.
        public var told: Bool?

        public init(passed: Key? = nil, failed: Failure? = nil) {
            self.passed = passed
            self.failed = failed
        }

        /// Whether Bluezone may control the fans.
        func proves(_ key: Key) -> Bool { passed == key && failed?.key != key && begun == nil }

        /// Whether the controller may run the check by itself: this Mac has passed one, not for this macOS and this
        /// check or with one begun since, and hasn't failed this one. After three begun it waits for the owner.
        func mayRepeat(for key: Key) -> Bool {
            passed?.model == key.model && !proves(key) && failed?.key != key && !waits
        }

        var waits: Bool { begun ?? 0 >= 3 }

        /// A failure: of a pass for the same key only that this Mac once had one is left, under no check's version, so
        /// another macOS is checked by itself and this pass never counts again.
        mutating func fail(_ failure: Failure) {
            if passed == failure.key { passed?.check = 0 }
            (failed, begun, told) = (failure, nil, nil)
        }
    }

    public struct Failure: Codable, Equatable, Sendable {
        public var key: Key
        public var step: String
        public var reason: String
        public var report: String
        /// The owner must still be told: the controller ran the check by itself.
        public var untold: Bool
    }

    public enum Outcome: Equatable, Sendable {
        case passed
        case failed(step: String, reason: String)
        case inconclusive(String)
    }

    private enum Phase { case start, take, raise, release, resume }

    /// The least a fan is raised, rpm, and the least room it needs below its maximum.
    static let raise = 600.0
    static let room = 300.0
    /// Ticks before the first fan is taken: the release the check began with has landed, and macOS has set a target.
    static let startTicks = 10
    /// How long macOS gets to bring a fan down from Bluezone's speed, some 26 rpm a second, until there is room.
    static let roomTicks = 120
    static let followTicks = 20
    static let releaseTicks = 10
    static let resumeTicks = 60
    /// How many ticks in a row must show a thing for it to be proven: any one reading may be wrong.
    static let proof = 3

    private let machine: Machine
    private var index = 0
    private var phase = Phase.start
    /// Ticks in all, in this phase, and in a row that showed what this phase waits for.
    private var ticks = 0
    private var waited = 0
    private var shown = 0
    /// The fan's speed and macOS's target before it was taken, and the target raised above them.
    private var speed = 0.0
    private var base = 0.0
    private var raised = 0.0
    /// `raised` as the SMC kept it, once it has: perhaps rounded. A target a quarter rpm away is someone else's.
    private var written: Double?
    /// macOS didn't set the fan again: it is taken once more and left at its maximum, not at the check's speed.
    private var stranded = false
    private var unreadable = 0
    private var logged: [FanReading?]
    /// What it did and saw, a line each, with the seconds since it began.
    public private(set) var log: [String] = []

    init(machine: Machine) {
        self.machine = machine
        logged = machine.fans.map { _ in nil }
    }

    /// macOS has had the fan back for 10 s, the hand-back included, without setting it, or the fan was taken again for
    /// it: ended now, the check hasn't cleared it.
    var doubtful: Bool { stranded || phase == .resume && waited + Self.proof >= Self.startTicks }

    private var fan: Fan { machine.fans[index] }
    private var name: String { machine.fans.count > 1 ? "fan \(index + 1)" : "the fan" }
    private var Name: String { name.prefix(1).uppercased() + name.dropFirst() }

    /// What it is doing, in words.
    public var step: String {
        switch phase {
        case .start: waited > Self.startTicks ? "Waiting for macOS to slow \(name)" : "Reading \(name)"
        case .take: "Taking \(name) from macOS"
        case .raise: "Speeding up \(name)"
        case .release: "Handing \(name) back to macOS"
        case .resume: "Waiting for macOS to set \(name)’s speed"
        }
    }

    /// How far it is, 0 to 1.
    public var progress: Double {
        let done: Double = switch phase {
        case .start: 0
        case .take: 0.1
        case .raise: 0.2 + 0.4 * min(1, Double(waited) / 8)
        case .release: 0.65
        case .resume: 0.85
        }
        return (Double(index) + done) / Double(machine.fans.count)
    }

    /// One tick, with every fan just read. Returns how it ended, once it has; the caller releases every fan then,
    /// whatever it was. `asked` is set when it wrote mode 1.
    mutating func tick(_ readings: [FanReading], fans: FanControl, asked: inout Bool) -> Outcome? {
        note(readings)
        ticks += 1
        waited += 1
        let outcome = advance(readings, fans: fans, asked: &asked)
        // However taking the fan once more ended, macOS not setting it is what was found.
        if stranded, let outcome, outcome != .passed { return notSetAgain(fast: false) }
        return outcome
    }

    private mutating func advance(_ readings: [FanReading], fans: FanControl, asked: inout Bool) -> Outcome? {
        for (other, reading) in readings.enumerated() where other != index {
            if let mode = reading.mode, mode != 0 { return .inconclusive("Something else is controlling fan \(other + 1).") }
        }
        guard let mode = readings[index].mode, let target = readings[index].target, let actual = readings[index].actual else {
            unreadable += 1
            return unreadable < 5 ? nil : fail("\(Name)’s speed can’t be read.")
        }
        unreadable = 0

        switch phase {
        case .start:
            guard ticks > Self.startTicks else { return nil }
            guard mode == 0 else { return .inconclusive("Something else is controlling \(name).") }
            let above = max(target, actual, fan.minimum)
            guard fan.maximum - above >= Self.room else {
                return waited < Self.roomTicks ? nil
                    : .inconclusive("\(Name) is already close to its maximum. Try again when the Mac is less busy.")
            }
            (speed, base) = (actual, max(target, actual))
            // Half an rpm, and never the maximum: a target macOS is unlikely to set itself.
            return take(at: min(above + max(Self.raise, 0.12 * fan.maximum), fan.maximum - 1).rounded(.down) + 0.5, fans, &asked)

        case .take:
            guard mode == 1 else {
                return waited < Int(FanControl.settle) ? nil : fail("\(Name) didn’t accept Bluezone’s control.")
            }
            say("\(fan.targetKey) = \(raised)")
            let result = fans.command(fan, raised)
            guard result == 0 else { return fail("\(Name) refused the speed Bluezone set.", result) }
            enter(.raise)

        case .raise:
            guard mode == 1 else { return .inconclusive("macOS or another app took \(name) back during the check.") }
            if written != nil {
                guard isWritten(target) else { return .inconclusive("Something else changed \(name)’s speed during the check.") }
            } else {
                guard abs(target - raised) <= 1 else {
                    return waited < Int(FanControl.settle) ? nil : fail("\(Name) didn’t accept the speed Bluezone set.")
                }
                written = target
            }
            // The rise from the fan's own speed: a worn fan runs some percent under any target, and still follows.
            guard shows(actual >= speed + 0.7 * (raised - base)) else {
                return waited < Self.followTicks ? nil : fail("\(Name) didn’t speed up when Bluezone asked it to.")
            }
            say("\(fan.mode) = 0")
            fans.releaseNow([fan])
            enter(.release)

        case .release:
            if mode != 0 { fans.releaseNow([fan]) }
            guard shows(mode == 0) else {
                return waited < Self.releaseTicks ? nil
                    : fail("\(Name) didn’t go back to macOS. Restart the Mac.")
            }
            enter(.resume)

        case .resume:
            guard mode == 0 else { return fail("\(Name) didn’t stay with macOS. Restart the Mac.") }
            if shows(!isWritten(target)) {
                say("macOS set its own target")
                stranded = false
                guard index + 1 < machine.fans.count else {
                    say("passed")
                    return .passed
                }
                index += 1
                enter(.start)
            } else if stranded {
                guard waited >= Self.startTicks else { return nil }
                stranded = false
                return notSetAgain(fast: isWritten(target))
            } else if waited >= Self.resumeTicks {
                // Or macOS wants the very speed the check left. Either way: the maximum, and once more.
                stranded = true
                (speed, base) = (actual, target)
                return take(at: fan.maximum, fans, &asked)
            }
        }
        return nil
    }

    private mutating func take(at target: Double, _ fans: FanControl, _ asked: inout Bool) -> Outcome? {
        (raised, written, asked) = (target, nil, true)
        say("\(fan.mode) = 1")
        let result = fans.request(fan)
        guard result == 0 else { return fail("\(Name) refused Bluezone’s control.", result) }
        enter(.take)
        return nil
    }

    private func isWritten(_ target: Double) -> Bool { written.map { abs(target - $0) < 0.25 } ?? false }

    /// Whether this tick and the ones before it, `proof` in a row, showed it.
    private mutating func shows(_ holds: Bool) -> Bool {
        shown = holds ? shown + 1 : 0
        return shown >= Self.proof
    }

    /// A line of the log.
    mutating func say(_ line: String) { log.append("\(ticks) s  fan \(index + 1)  \(line)") }

    private mutating func enter(_ phase: Phase) {
        self.phase = phase
        (waited, shown) = (0, 0)
    }

    /// macOS didn't set the fan again; `fast`: it was left at its maximum.
    private func notSetAgain(fast: Bool) -> Outcome {
        .failed(step: "Waiting for macOS to set \(name)’s speed",
                reason: "macOS didn’t set \(name)’s speed again. "
                    + (fast ? "It runs at full speed until the Mac restarts."
                        : "Restart the Mac."))
    }

    private func fail(_ reason: String, _ result: UInt8 = 0) -> Outcome {
        .failed(step: step, reason: reason + (result == 0 ? "" : " (SMC result 0x\(String(result, radix: 16)))"))
    }

    /// Logs each fan's reading when it changed: the mode, the target, or the speed by 50 rpm.
    private mutating func note(_ readings: [FanReading]) {
        for (fan, now) in readings.enumerated() {
            if let last = logged[fan], last.mode == now.mode, last.target == now.target,
               abs((last.actual ?? 0) - (now.actual ?? 0)) < 50 { continue }
            logged[fan] = now
            func text(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "unreadable" }
            log.append("\(ticks) s  fan \(fan + 1)  mode \(now.mode.map(String.init) ?? "unreadable"), target \(text(now.target)), "
                       + "actual \(text(now.actual))")
        }
    }
}

/// What a running check is asked for, and what it needs to know of the Mac.
extension FanCheck {
    /// The text of a failed check, for a bug report: the versions, what the SMC has and the check's log. `about` names
    /// Bluezone's version, the model and macOS's; nothing here names the Mac or its owner.
    static func report(_ about: [String], smc: SMCAccess, step: String, reason: String, log: [String]) -> String {
        (["Bluezone fan check \(version): failed", "Step: \(step)", "Reason: \(reason)", ""] + about + [""]
            + Probe.fans(smc) + Probe.sensors(smc) + ["", "Log:"] + log).joined(separator: "\n")
    }
}
