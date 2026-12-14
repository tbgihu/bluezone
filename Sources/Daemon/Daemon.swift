import Foundation
import notify
import SystemConfiguration
@preconcurrency import XPC

/// The running controller: the 1 Hz tick that drives the supervisor, records sniffler's minutes and evaluates its
/// days, and the requests the app sends through `Service`. Everything runs on the main queue.
@MainActor
final class Daemon {
    /// The one controller of this process, for the C callbacks (`Power`).
    static var shared: Daemon?

    private let machine: Machine?
    private let unsupported: String?
    private var supervisor: Supervisor?
    private(set) var config: Config
    private let history: HistoryStore?
    private var sniffler: Sniffler
    private var minutes = MinuteAccumulator()
    private var last: Tick?
    private var ssd: Double?
    private var pressureToken: Int32 = 0
    private var pressure: UInt8 = 0
    private var nextEvaluation = Date() + 60
    /// `nil` while there is nothing to tell; at first whatever an earlier run left untold.
    private var lastNotification: Date? = .distantPast
    private var subscribers: [xpc_connection_t] = []
    private let about = Version()
    /// When macOS's line was last saved.
    private var lineSaved = Date()
    private var releaseFailures = 0
    private var savedRecord = FanCheck.Record()

    init() {
        let now = Date()
        let smc = SMC()
        var reason = smc == nil ? "Bluezone can’t open this Mac’s SMC." : nil
        var machine: Machine?
        if let smc {
            switch Discovery.discover(smc) {
            case .supported(let found): machine = found
            case .unsupported(let why): reason = why
            }
        }
        self.machine = machine
        unsupported = reason

        // A missing file is a fresh install: Off. A file that can't be read leaves the fans to macOS until a preset
        // is chosen.
        var loaded: Config? = Config()
        if let data = try? Data(contentsOf: Paths.config) {
            do {
                loaded = try Config.load(data)
            } catch {
                log.error("cannot use \(Paths.config.path, privacy: .public): \(String(describing: error), privacy: .public)")
                loaded = nil
            }
        }
        config = loaded ?? Config()

        let starts = (try? String(contentsOf: Paths.starts, encoding: .utf8))?.split(separator: "\n").compactMap { Double($0) } ?? []
        let (kept, crashLoop) = Supervisor.starts(starts, now: now.timeIntervalSince1970)
        try? kept.map { String($0) }.joined(separator: "\n").write(to: Paths.starts, atomically: true, encoding: .utf8)
        if crashLoop { log.fault("5 starts in 10 minutes: the fans stay with macOS for a while") }

        let line = (try? Data(contentsOf: Paths.macOSLine)).flatMap { try? JSONDecoder().decode(MacOSLine.self, from: $0) }
        if let smc, let machine {
            savedRecord = (try? Data(contentsOf: Paths.check))
                .flatMap { try? JSONDecoder().decode(FanCheck.Record.self, from: $0) } ?? FanCheck.Record()
            let model = Probe.sysctl("hw.model")
            supervisor = Supervisor(smc: smc, machine: machine, config: loaded, macOS: line, record: savedRecord,
                                    key: FanCheck.Key(model: model, system: Probe.sysctl("kern.osversion")),
                                    about: ["Bluezone \(about.description)",
                                            "\(model), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"],
                                    crashLoop: crashLoop, now: now, wait: { usleep(UInt32($0 * 1_000_000)) })
        }
        do {
            history = try HistoryStore(folder: Paths.history)
        } catch {
            log.error("cannot open the history folder: \(error, privacy: .public)")
            history = nil
        }
        sniffler = Sniffler(state: history?.loadState() ?? SnifflerState())
        minutes.mark(.start)
        notify_register_check("com.apple.system.thermalpressurelevel", &pressureToken)
        if let reason { log.notice("unsupported: \(reason, privacy: .public)") }
    }

    var fans: [Fan] { machine?.fans ?? [] }
    /// Whether it drives fans at all: only then is it one of their owners for the guard.
    var supervising: Bool { supervisor != nil }

    // MARK: - Tick

    func tick() {
        heartbeat.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
        guard let supervisor else { return }
        let now = Date()
        let before = supervisor.state
        let tick = supervisor.tick(now: now)
        if tick.state != before { log.notice("\(String(describing: before), privacy: .public) -> \(String(describing: tick.state), privacy: .public)") }
        if supervisor.releaseFailures > releaseFailures {
            releaseFailures = supervisor.releaseFailures
            log.fault("a fan didn’t stay at mode 0 after a release (\(self.releaseFailures) so far): released again")
        }
        if supervisor.record != savedRecord { saveCheck() }
        last = tick
        if let value = tick.ssd { ssd = value }
        if tick.power != nil {
            var level: UInt64 = 0
            notify_get_state(pressureToken, &level)
            pressure = UInt8(clamping: level)
        }
        if let minute = minutes.add(tick, pressure: pressure, curve: CurveID.of(config, state: tick.state),
                                    fanMaximum: machine?.fans.first?.maximum) {
            record(minute)
        }
        if now >= nextEvaluation { evaluate(now: now) }
        if let lastNotification, now.timeIntervalSince(lastNotification) >= 3600 { notifyApp(now: now) }
        if !subscribers.isEmpty { broadcast() }
    }

    private func record(_ minute: MinuteRecord) {
        if Date().timeIntervalSince(lineSaved) >= 3600 { saveLine() }
        guard let history else { return }
        do {
            try history.append(minute)
        } catch {
            log.error("cannot record a minute: \(error, privacy: .public)")
        }
        if let finding = sniffler.observe(minute, fan: machine?.fans.first) {
            log.notice("sniffler: \(finding.kind.rawValue, privacy: .public)")
            saveSniffler()
            notifyApp(now: Date(), force: true)
        }
    }

    /// Once a day after 04:00 local time (and once soon after starting): aggregates every complete UTC day not
    /// yet aggregated, then evaluates sniffler's daily detectors.
    private func evaluate(now: Date) {
        var next = Calendar.current.date(bySettingHour: 4, minute: 0, second: 0, of: now) ?? now + 86400
        if next <= now { next = Calendar.current.date(byAdding: .day, value: 1, to: next) ?? now + 86400 }
        nextEvaluation = next
        guard let history, let machine else { return }
        let complete = Sniffler.day(of: now) - 1
        var day = max((sniffler.state.aggregated ?? complete - 1) + 1, complete - 400)
        while day <= complete {
            let start = UInt32((day + 18262) * 1440)
            let records = DayAggregator.aggregate(day: day, minutes: history.minutes(from: start - 9, through: start + 1439))
            do {
                try history.append(records)
            } catch {
                log.error("cannot record day \(day): \(error, privacy: .public)")
                return
            }
            sniffler.state.aggregated = day
            day += 1
        }
        let found = sniffler.evaluate(through: complete, days: history.dayRecords(), fan: machine.fans.first)
        history.prune(now: now)
        saveSniffler()
        for finding in found { log.notice("sniffler: \(finding.kind.rawValue, privacy: .public)") }
        if !found.isEmpty { notifyApp(now: now, force: true) }
    }

    /// What was learned of macOS, hourly and on exit.
    private func saveLine() {
        guard let supervisor else { return }
        lineSaved = Date()
        do {
            try JSONEncoder().encode(supervisor.macOS).write(to: Paths.macOSLine, options: .atomic)
        } catch {
            log.error("cannot save what macOS runs the fans at: \(error, privacy: .public)")
        }
    }

    /// What a fan check found, as soon as it has, and that one has begun, before it takes a fan (`FanCheck.startTicks`).
    /// A result that can't be saved still counts until the controller exits; a check whose beginning can't be doesn't run.
    private func saveCheck() {
        guard let supervisor else { return }
        savedRecord = supervisor.record
        let status = supervisor.checkStatus
        log.notice("fan check: \(status.state.rawValue, privacy: .public) \(status.reason ?? "", privacy: .public)")
        do {
            try Wire.encode(savedRecord).write(to: Paths.check, options: .atomic)
        } catch {
            log.error("cannot save the fan check: \(error, privacy: .public)")
            supervisor.cancelCheck("Bluezone couldn’t save that the check had begun.", now: Date())
        }
        if status.notice != nil { notifyApp(now: Date(), force: true) }
    }

    private func saveSniffler() {
        do {
            try history?.save(sniffler.state)
        } catch {
            log.error("cannot save sniffler's state: \(error, privacy: .public)")
        }
    }

    /// A root process can't post a notification, so the app does it: opened in the console user's session with
    /// `--notify`, it posts one per undelivered finding, and one for a fan check the controller ran by itself that
    /// failed, or for too many cut short, says which were delivered, and quits. `config.notify` is about the findings
    /// alone: a check changes who cools the Mac, so it is always told. Tried at once for a new one and hourly while one is
    /// undelivered (no one may be logged in).
    private func notifyApp(now: Date, force: Bool = false) {
        guard config.notify && sniffler.state.findings.contains(where: { !$0.delivered })
                || supervisor?.checkStatus.notice != nil else {
            lastNotification = nil
            return
        }
        if !force, let lastNotification, now.timeIntervalSince(lastNotification) < 3600 { return }
        lastNotification = now
        var uid: uid_t = 0
        guard let user = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?, uid != 0, user != "loginwindow" else { return }
        run("/bin/launchctl", ["asuser", String(uid), "/usr/bin/open", "-g", "-j", "-a", Paths.app.path, "--args", "--notify"])
    }

    // MARK: - Power and exit

    func willSleep() {
        supervisor?.willSleep(now: Date())
        minutes.mark(.start)
    }

    func didWake() {
        supervisor?.didWake(now: Date())
        minutes.mark(.start)
    }

    /// SIGTERM: macOS gets the fans, the minute under way is kept.
    func stop() {
        supervisor?.stop(now: Date())
        if supervisor?.record != savedRecord { saveCheck() }
        saveLine()
        if let minute = minutes.finish() { try? history?.append(minute) }
        saveSniffler()
    }

    // MARK: - Requests

    func subscribe(_ peer: xpc_connection_t) {
        if !subscribers.contains(where: { $0 === peer }) { subscribers.append(peer) }
    }

    func unsubscribe(_ peer: xpc_connection_t) {
        subscribers.removeAll { $0 === peer }
    }

    private func broadcast() {
        let message = Service.message(Reply(status: status()))
        for peer in subscribers { xpc_connection_send_message(peer, message) }
    }

    func handle(_ request: Request) -> Reply {
        var changed = config
        switch request {
        case .status, .subscribe:
            return Reply(status: status())
        case .setPreset(let preset):
            guard supervisor != nil else { return Reply(error: unsupported) }
            guard preset != .custom || config.custom != nil else { return Reply(error: "There’s no custom curve yet.") }
            changed.preset = preset
        case .setCurve(let curve):
            guard supervisor != nil else { return Reply(error: unsupported) }
            if let problem = curve.problem { return Reply(error: problem) }
            changed.custom = curve.lifted
            changed.preset = .custom
        case .setUpdates(let mode):
            changed.updates = mode
        case .setNotify(let notify):
            changed.notify = notify
        case .update(let action):
            do {
                try FileManager.default.createDirectory(at: Paths.updateRequest.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data(action.rawValue.utf8).write(to: Paths.updateRequest, options: .atomic)
            } catch {
                return Reply(error: "Couldn’t check for updates: \(error.localizedDescription)")
            }
            run("/bin/launchctl", ["kickstart", "system/\(Paths.updater)"])
            return Reply(status: status())
        case .check:
            guard let supervisor else { return Reply(error: unsupported) }
            return Reply(error: supervisor.startCheck(now: Date()), status: status())
        case .acknowledge(let id):
            sniffler.acknowledge(id)
            saveSniffler()
            return Reply(status: status())
        case .resetBaseline:
            sniffler.resetBaseline(day: Sniffler.day(of: Date()))
            saveSniffler()
            return Reply(status: status())
        case .delivered(let ids):
            sniffler.delivered(ids)
            saveSniffler()
            if ids.contains(CheckStatus.noticeID) { supervisor?.toldOfCheck() }
            return Reply(status: status())
        }
        if let problem = changed.problem { return Reply(error: problem) }
        do {
            try FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
            try changed.encoded().write(to: Paths.config, options: .atomic)
        } catch {
            return Reply(error: "Couldn’t save the settings: \(error.localizedDescription)")
        }
        if changed.curve != config.curve { minutes.mark(.config) }
        config = changed
        if case .setPreset(.off) = request { supervisor?.cancelCheck(now: Date()) }
        supervisor?.apply(changed, now: Date())
        return Reply(status: status())
    }

    func status() -> Status {
        var status = supervisor.map { Status($0.state) } ?? Status(state: .unsupported, reason: unsupported)
        status.preset = config.preset
        status.custom = config.custom
        status.unreleased = supervisor?.unreleased == true ? true : nil
        status.measured = supervisor?.macOS.measured
        status.check = supervisor?.checkStatus
        status.temperature = supervisor?.temperature
        status.ssd = ssd
        status.fans = fans.enumerated().map { index, fan in
            let reading = last?.fans[index]
            return FanStatus(actual: reading?.actual, target: reading?.target, minimum: fan.minimum, maximum: fan.maximum,
                             mode: reading?.mode)
        }
        status.findings = sniffler.state.findings
        status.notify = config.notify
        status.updates = config.updates
        status.update = (try? Data(contentsOf: Paths.updateStatus)).flatMap { Wire.decode(UpdateStatus.self, from: $0) }
        status.version = about.version
        status.build = about.build
        status.commit = about.commit
        return status
    }

    /// Starts a helper process without waiting for it.
    private func run(_ path: String, _ arguments: [String]) {
        do {
            try Process.run(URL(filePath: path), arguments: arguments)
        } catch {
            log.error("cannot run \(path, privacy: .public): \(error, privacy: .public)")
        }
    }
}

/// The version, build number and commit this controller was built from (its embedded Info.plist).
struct Version {
    let version: String
    let build: String
    let commit: String

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        build = info["CFBundleVersion"] as? String ?? "unknown"
        commit = info["BluezoneCommit"] as? String ?? "unknown"
    }

    var description: String { "\(version) build \(build) (\(commit))" }
}
