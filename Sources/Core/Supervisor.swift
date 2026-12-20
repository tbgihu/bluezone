import Foundation

/// Why macOS has the fans back although a preset is chosen. Each is a fact about control, never a judgement of a
/// temperature.
public enum HoldReason: String, Codable, Sendable {
    /// The control temperature was implausible for 10 ticks, or didn't change for 10 minutes.
    case sensor
    /// The SMC refused to take a fan, or refused 3 writes in a row.
    case rejected
    /// Something else changed a fan's mode or target more than 3 times in 10 minutes.
    case reclaimed
    /// A fan ran below half its target for a minute.
    case fan
    /// The controller started 5 times in 10 minutes.
    case crashloop
    /// The configuration couldn't be read; held until a preset is chosen.
    case config
    /// No pass of the fan check for this Mac and macOS build (`CheckStatus`).
    case check
}

/// Who drives the fans, and why.
public enum SupervisorState: Equatable, Sendable {
    /// Preset Off: macOS.
    case off
    /// The fan check, one fan at a time.
    case checking
    /// Taking the fans from macOS, one try a tick.
    case acquiring
    /// Bluezone.
    case controlling
    /// macOS, after a fault, until `until` (`nil`: until the configuration changes).
    case held(HoldReason, until: Date?)
    /// macOS, while the Mac sleeps and for 5 s after it wakes.
    case asleep
    /// macOS, for good: the controller is exiting.
    case stopped

    /// Whether Bluezone may have a fan's mode set.
    var mayHoldFans: Bool { self == .checking || self == .acquiring || self == .controlling }
}

/// What one tick read.
public struct Tick: Sendable {
    public var time: Date
    /// The control temperature as read, and as filtered.
    public var raw: Double?
    public var temperature: Double?
    public var fans: [FanReading]
    /// Read every 10th tick only; `nil` in between.
    public var ssd: Double?
    public var power: Double?
    public var die: Double?
    public var reference: Double?
    public var state: SupervisorState
    /// A fan isn't verifiably back at mode 0 although macOS should have it: mode 0 is written every tick until it
    /// reads 0 for 3 ticks in a row.
    public var unreleased = false
}

/// The failsafe state machine around the controller. Every state but `controlling`, `acquiring` and `checking` leaves
/// the fans to macOS, and every way into one of them releases first (`FanControl.release`), as does starting. Driven by the
/// controller's tick (1 Hz), with time passed in so the tests run it on simulated hardware. DESIGN.md lists the
/// safety invariants it keeps.
public final class Supervisor {
    public let machine: Machine
    public private(set) var config: Config
    public private(set) var state: SupervisorState
    private let fans: FanControl
    /// What macOS typically runs the fans at, for the window.
    public private(set) var macOS: MacOSLine
    private var controller: Controller?
    private var filter = TemperatureFilter()
    private var ssd = Smoothing(tau: 30)
    /// What was last written to each fan's target, as the SMC stores it (single precision).
    private var written: [Double]
    private var lastTick: Date?
    private var ticks = 0

    // Faults.
    private var invalid = 0
    private var lastRaw: Double?
    private var rawChanged: Date
    private var tries = 0
    private var refusals = 0
    private var reclaims: [Date] = []
    private var slow: [Date?]
    /// Holds in a row, for the backoff: 1, 2, 4… up to 30 minutes. Forgotten after 30 minutes of control.
    private var holds = 0
    private var controllingSince: Date?
    private var wakeAt: Date?

    // The fan check.
    /// What a pass must be for, and what Bluezone and the Mac are called in a failed check's report.
    private let key: FanCheck.Key
    private let about: [String]
    public private(set) var record: FanCheck.Record
    private var check: FanCheck?
    /// `record.begun` before the running check.
    private var begunBefore: Int?
    /// Whether the running check was started by the controller itself.
    private var unasked = false
    /// The hold that goes on after the running check (settings that can't be read, a crash loop) or the sleep.
    private var interrupted: SupervisorState?
    /// Why the last check couldn't tell; `nil` once another runs.
    private var inconclusive: String?
    /// Whether Bluezone may take the fans: the check passed on this Mac under this macOS.
    public var proven: Bool { record.proves(key) }
    /// When this takeover wrote mode 1; `nil` before it has.
    private var requested: Date?
    /// When Bluezone last wrote mode 1 to any fan.
    private var lastRequest: Date?
    /// Per fan, when it was last put back after something else changed it.
    private var reasserted: [Date?]
    /// Releases that didn't settle at mode 0, for the controller to report.
    public private(set) var releaseFailures = 0
    /// Whether a release hasn't settled yet, and the ticks in a row every fan has read 0 since.
    public private(set) var unreleased = false
    private var zeros = 0

    public static let invalidTicks = 10
    public static let staleAfter: TimeInterval = 600
    public static let acquireTries = 3
    public static let refusalsInARow = 3
    public static let reclaimWindow: TimeInterval = 600
    public static let reclaimsAllowed = 3
    public static let slowFor: TimeInterval = 60
    public static let wakeDelay: TimeInterval = 5
    public static let longestHold: TimeInterval = 1800
    /// A command is written when it has moved this far, rpm, or reached what the curve asks for.
    public static let writeStep = 20.0
    /// For this long after Bluezone last wrote mode 1, a fan found off mode 0 while macOS should have it (a late
    /// mode 1) is released again.
    public static let strayWindow: TimeInterval = 120

    /// Starts as the controller starts, and releases the fans before anything else, whatever an earlier run left.
    /// `config` is `nil` when the file couldn't be read: macOS keeps the fans until a preset is chosen. `macOS` is
    /// the line saved by an earlier run, if any; `record` what the fan checks so far found, and `key` what a pass must
    /// be for. `about` heads a failed check's report.
    public init(smc: SMCAccess, machine: Machine, config: Config?, macOS: MacOSLine?, record: FanCheck.Record, key: FanCheck.Key,
                about: [String] = [], crashLoop: Bool, now: Date, wait: @escaping (Double) -> Void) {
        self.machine = machine
        self.record = record
        self.key = key
        self.about = about
        self.config = config ?? Config()
        fans = FanControl(smc: smc, wait: wait)
        self.macOS = macOS.flatMap { $0.fits(model: key.model, fans: machine.fans.count) ? $0 : nil }
            ?? MacOSLine(model: key.model, fans: machine.fans.count)
        written = machine.fans.map { _ in 0 }
        slow = machine.fans.map { _ in nil }
        reasserted = machine.fans.map { _ in nil }
        rawChanged = now
        state = .off
        releaseAll()
        if crashLoop {
            hold(.crashloop, now: now)
        } else if config == nil {
            hold(.config, now: now)
        } else if self.config.curve != nil {
            state = .acquiring
        }
    }

    /// One tick: reads the sensors and fans, acts on faults, and commands the fans while controlling.
    public func tick(now: Date) -> Tick {
        let dt = lastTick.map { min(max(now.timeIntervalSince($0), 0.1), 2) } ?? 1
        lastTick = now
        let raw = machine.control.read(fans.smc)
        if filter.add(raw, dt: dt) { invalid = 0 } else { invalid += 1 }
        if raw != lastRaw { lastRaw = raw; rawChanged = now }
        var tick = Tick(time: now, raw: raw, temperature: filter.value, fans: machine.fans.map(fans.read), state: state)
        if ticks % 10 == 0 {
            tick.ssd = machine.ssd?.read(fans.smc)
            if let value = tick.ssd { ssd.add(value, dt: 10) }
            tick.power = machine.power.flatMap(fans.smc.float)
            tick.die = machine.die.flatMap(fans.smc.float)
            tick.reference = machine.reference.flatMap(fans.smc.float)
        }
        ticks += 1

        if !state.mayHoldFans { verifyRelease(tick.fans, now: now) }

        switch state {
        case .held(let reason, let until):
            if let until, now >= until, reason != .config { state = .acquiring; tries = 0; acquire(now: now) }
        case .asleep:
            guard let wakeAt, now >= wakeAt else { break }
            self.wakeAt = nil
            if !resume() { state = .acquiring; tries = 0; acquire(now: now) }
        case .checking:
            step(tick.fans, now: now)
        case .acquiring:
            acquire(now: now)
        case .controlling:
            control(tick.fans, now: now)
        case .off, .stopped:
            break
        }
        if !state.mayHoldFans { learn(tick.fans, now: now) }
        tick.state = state
        tick.unreleased = unreleased
        return tick
    }

    /// A new configuration from the window. Off hands the fans back at once; a curve takes them, or changes the
    /// curve in use without a step.
    public func apply(_ config: Config, now: Date) {
        self.config = config
        switch interrupted {
        case .held(.config, _), .held(.check, _): interrupted = nil
        default: break
        }
        if state == .checking { return }                                // goes on, then follows the new preset
        guard let curve = config.curve else {
            if state.mayHoldFans { releaseAll() }
            controller = nil
            interrupted = nil
            if state != .stopped { state = .off }
            return
        }
        switch state {
        case .off, .held(.config, _), .held(.check, _):
            holds = 0
            state = .acquiring
            tries = 0
        case .controlling:
            controller?.curve = curve
        default:
            break
        }
    }

    /// Before the Mac sleeps: macOS gets the fans, so a sleep or a wake without the controller is never stuck. A hold
    /// goes on after it.
    public func willSleep(now: Date) {
        wakeAt = nil
        abandon("The Mac went to sleep during the check.")
        if state.mayHoldFans || unreleased { releaseLast(now: now) }
        controller = nil
        switch state {
        case .off, .stopped, .asleep: return
        case .held: interrupted = state
        case .checking, .acquiring, .controlling: break
        }
        state = .asleep
    }

    /// After it wakes: control resumes 5 s later.
    public func didWake(now: Date) {
        if state == .asleep { wakeAt = now + Self.wakeDelay }
    }

    /// The controller is exiting (SIGTERM, an update, an uninstall): macOS gets the fans for good.
    public func stop(now: Date) {
        abandon("The check was interrupted.")
        releaseLast(now: now)
        controller = nil
        state = .stopped
    }

    /// The controller's starts in the last 10 minutes, this one added, and whether they make a crash loop (5 or
    /// more). A start dated in the future (the clock was set back) is dropped.
    public static func starts(_ previous: [TimeInterval], now: TimeInterval) -> (kept: [TimeInterval], loop: Bool) {
        let kept = previous.filter { $0 <= now && now - $0 < 600 } + [now]
        return (kept, kept.count >= 5)
    }

    /// The filtered control temperature, and the fans' commands while controlling.
    public var temperature: Double? { filter.value }
    public var commands: [Double]? { controller?.commands }

    // MARK: - States

    private func take(_ curve: Curve, start: [Double], now: Date) {
        controller = Controller(curve: curve, fans: machine.fans, start: start)
        state = .controlling
        controllingSince = now
        requested = nil
        refusals = 0
        reclaims = []
        slow = machine.fans.map { _ in nil }
        reasserted = machine.fans.map { _ in nil }
    }

    /// One try a tick: mode 1 written once, then read each tick until every fan reads 1, for up to
    /// `FanControl.settle`. Then the targets: never a step down from the fan's speed or macOS's target.
    /// A try that fails releases, since the mode may still land.
    ///
    /// The only way to `controlling`, and so the one place that keeps Bluezone off fans it hasn't been proven on:
    /// without a pass for this Mac and macOS it checks first, if it may by itself, or leaves them to macOS.
    private func acquire(now: Date) {
        guard let curve = config.curve else { state = .off; return }
        guard proven else {
            if record.mayRepeat(for: key) { return begin(unasked: true, now: now) }
            return hold(.check, now: now)
        }
        if requested == nil {
            lastRequest = now
            requested = now
            guard machine.fans.map(fans.request).allSatisfy({ $0 == 0 }) else { return failed(now: now) }
        }
        let readings = machine.fans.map(fans.read)
        guard readings.allSatisfy({ $0.mode == 1 }) else {
            if let requested, now.timeIntervalSince(requested) >= FanControl.settle { failed(now: now) }
            return
        }
        // Neither the target nor the speed read: nothing says macOS ran the fan slower than its maximum.
        let start = zip(machine.fans, readings).map { fan, reading in
            reading.target == nil && reading.actual == nil ? fan.maximum
                : fan.clamp(max(reading.target ?? fan.minimum, reading.actual ?? fan.minimum))
        }
        guard zip(machine.fans, start).allSatisfy({ fans.command($0, $1) == 0 }) else { return failed(now: now) }
        take(curve, start: start, now: now)
        written = start.map { Double(Float($0)) }
    }

    private func failed(now: Date) {
        tries += 1
        if tries >= Self.acquireTries { hold(.rejected, now: now) } else { releaseAll() }
    }

    /// While macOS drives every fan and the sensor is sound, its targets go into the line the window draws. Not on a
    /// Mac whose fan check failed: there a target may be one Bluezone left behind.
    private func learn(_ readings: [FanReading], now: Date) {
        let targets = readings.compactMap { $0.mode == 0 ? $0.target : nil }
        guard invalid == 0, now.timeIntervalSince(rawChanged) < 60, record.failed?.key != key, targets.count == machine.fans.count,
              let temperature = filter.value else { return macOS.interrupt() }
        macOS.observe(targets, at: temperature)
    }

    private func control(_ readings: [FanReading], now: Date) {
        if invalid >= Self.invalidTicks || now.timeIntervalSince(rawChanged) >= Self.staleAfter {
            return hold(.sensor, now: now)
        }
        for (index, fan) in machine.fans.enumerated() {
            let reading = readings[index]
            // Someone else changed the fan: put it back, give it to them after the fourth time in 10 minutes. A mode
            // put back moments ago may not show yet: then only the target is written again.
            if reading.mode != 1 || abs((reading.target ?? -1) - written[index]) > 1 {
                if let since = reasserted[index], now.timeIntervalSince(since) < FanControl.settle {
                    if reading.mode == 1 { fans.command(fan, written[index]) }
                } else {
                    reclaims = reclaims.filter { now.timeIntervalSince($0) < Self.reclaimWindow } + [now]
                    if reclaims.count > Self.reclaimsAllowed { return hold(.reclaimed, now: now) }
                    reasserted[index] = now
                    if reading.mode != 1 {
                        lastRequest = now
                        _ = fans.request(fan)
                    }
                    fans.command(fan, written[index])
                }
            }
            // A fan far below its target for a minute isn't following: macOS gets it back.
            if let actual = reading.actual, written[index] >= fan.minimum, actual < written[index] / 2 {
                if let since = slow[index] {
                    if now.timeIntervalSince(since) >= Self.slowFor { return hold(.fan, now: now) }
                } else {
                    slow[index] = now
                }
            } else {
                slow[index] = nil
            }
        }
        guard var controller, let temperature = filter.value else { return }
        let commands = controller.step(temperature: temperature, ssd: ssd.value, dt: 1)
        self.controller = controller
        for (index, fan) in machine.fans.enumerated() {
            let command = Double(Float(commands[index]))
            let arrived = commands[index] == controller.wants[index]
            guard abs(command - written[index]) >= Self.writeStep || (arrived && command != written[index]) else { continue }
            if fans.command(fan, command) == 0 {
                written[index] = command
                refusals = 0
            } else {
                refusals += 1
                if refusals >= Self.refusalsInARow { return hold(.rejected, now: now) }
            }
        }
        if let since = controllingSince, now.timeIntervalSince(since) >= Self.longestHold { holds = 0 }
    }

    /// Back to the hold a check or a sleep interrupted, if any.
    private func resume() -> Bool {
        guard let interrupted else { return false }
        state = interrupted
        self.interrupted = nil
        return true
    }

    private func hold(_ reason: HoldReason, now: Date) {
        if state.mayHoldFans { releaseAll() }
        controller = nil
        controllingSince = nil
        // Nothing but a preset chosen, or a check that passes, changes these.
        guard reason != .config, reason != .check || record.mayRepeat(for: key) else {
            state = .held(reason, until: nil)
            return
        }
        let delay = min(Self.longestHold, 60 * pow(2, Double(holds)))
        holds += 1
        state = .held(reason, until: now + delay)
    }

    /// Mode 0 on every fan, whatever it reads. A release that doesn't settle is counted, for the controller to
    /// report, and kept up every tick (`verifyRelease`). The next takeover starts afresh.
    private func releaseAll() {
        requested = nil
        macOS.interrupt()
        if fans.release(machine.fans) {
            unreleased = false
        } else {
            if !unreleased { releaseFailures += 1 }
            unreleased = true
            zeros = 0
        }
    }

    // MARK: - The fan check

    /// Checks the fans now, whatever was found before. Returns why it can't, in words.
    public func startCheck(now: Date) -> String? {
        switch state {
        case .checking: return nil
        case .asleep, .stopped: return "Try again in a moment."
        case .off, .held, .acquiring, .controlling:
            begin(unasked: false, now: now)
            return nil
        }
    }

    /// Ends a running check without a result: macOS has the fans. For `reason`, or because Off was chosen, which the
    /// caller then applies: the preset before it isn't followed again, so the fans are released only once.
    public func cancelCheck(_ reason: String? = nil, now: Date) {
        guard state == .checking else { return }
        conclude(.inconclusive(reason ?? "Off was chosen during the check."), follow: reason != nil, now: now)
    }

    public var checkStatus: CheckStatus {
        if let check { return CheckStatus(state: .running, step: check.step, progress: check.progress) }
        if proven { return CheckStatus(state: .passed, reason: inconclusive) }
        // With a preset chosen, the owner may not know that macOS has had the fans since.
        let waiting = record.waits && record.told != true && config.curve != nil
            ? "The fan check was cut short \(record.begun!) times. Open Bluezone to run it again." : nil
        if let inconclusive { return CheckStatus(state: .inconclusive, reason: inconclusive, notice: waiting) }
        if let failed = record.failed, failed.key == key {
            let notice = "The fan check failed on this version of macOS. Open Bluezone for details."
            return CheckStatus(state: .failed, step: failed.step, reason: failed.reason, report: failed.report,
                               notice: failed.untold ? notice : nil)
        }
        if let begun = record.begun {
            return CheckStatus(state: .inconclusive,
                               reason: (begun == 1 ? "The last check was" : "The last \(begun) checks were")
                                   + " cut short.", notice: waiting)
        }
        return CheckStatus(state: .needed)
    }

    /// The owner was told of the failed check, or of the ones cut short.
    public func toldOfCheck() {
        record.failed?.untold = false
        if record.waits { record.told = true }
    }

    private func begin(unasked: Bool, now: Date) {
        interrupted = switch state {
        case .held(.config, _), .held(.crashloop, _): state
        default: nil
        }
        releaseAll()
        controller = nil
        controllingSince = nil
        self.unasked = unasked
        inconclusive = nil
        begunBefore = record.begun
        record.begun = (begunBefore ?? 0) + 1
        check = FanCheck(machine: machine)
        state = .checking
    }

    private func step(_ readings: [FanReading], now: Date) {
        var asked = false
        let outcome = check?.tick(readings, fans: fans, asked: &asked)
        if asked { lastRequest = now }
        if let outcome { conclude(outcome, now: now) }
    }

    /// The check is over: every fan goes back to macOS whatever it found, the result is kept, and the preset chosen
    /// is followed again.
    private func conclude(_ outcome: FanCheck.Outcome, follow: Bool = true, now: Date) {
        releaseAll()
        state = .off
        switch outcome {
        case .passed:
            record = FanCheck.Record(passed: key)
        case .failed(let step, let reason):
            record.fail(FanCheck.Failure(key: key, step: step, reason: reason,
                                         report: FanCheck.report(about, smc: fans.smc, step: step, reason: reason,
                                                                 log: check?.log ?? []),
                                         untold: unasked))
        case .inconclusive(let reason):
            abandon(reason)
        }
        check = nil
        tries = 0
        guard !resume(), follow, config.curve != nil else { return }
        if proven { state = .acquiring } else { hold(.check, now: now) }
    }

    /// The check ends without a result. An earlier one's warning stands, and so does its own.
    private func abandon(_ reason: String) {
        guard let check else { return }
        self.check = nil
        guard !check.doubtful else {
            inconclusive = reason + " macOS hadn’t set the fan’s speed again yet. Restart the Mac, or check again."
            return
        }
        record.begun = begunBefore
        inconclusive = reason
    }

    /// A release no tick follows (exit, sleep): a mode 1 written less than `FanControl.settle` ago may still land,
    /// so the release waits that long since it first.
    private func releaseLast(now: Date) {
        if let lastRequest, now.timeIntervalSince(lastRequest) < FanControl.settle {
            fans.wait(FanControl.settle - max(now.timeIntervalSince(lastRequest), 0))
        }
        releaseAll()
    }

    /// While macOS should have the fans: a release that hasn't settled, or a fan off mode 0 within `strayWindow`
    /// of Bluezone's last mode 1 (a mode 1 that landed late), gets mode 0 written every tick, without waiting, until
    /// every fan has read 0 for 3 ticks in a row.
    private func verifyRelease(_ readings: [FanReading], now: Date) {
        let allZero = readings.allSatisfy { $0.mode == 0 }
        if !unreleased {
            guard !allZero, let lastRequest, now.timeIntervalSince(lastRequest) < Self.strayWindow else { return }
            releaseFailures += 1
            unreleased = true
            zeros = 0
        }
        if allZero {
            zeros += 1
            if zeros >= 3 { unreleased = false }
        } else {
            zeros = 0
            fans.releaseNow(machine.fans)
        }
    }
}
