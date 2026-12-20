#if DEBUG
import Foundation

/// Debug builds only: `Bluezone --fake` runs the window on a simulated controller, so it can be developed and
/// looked at without the root controller. One 1,000 to 4,900 rpm fan on a heatsink whose load comes and goes;
/// macOS's own control is quiet first. Changes behave as the controller's do, refusals included; Check Now finds
/// an update. The fan check is needed first, and passes; `--fake failed` and `--fake inconclusive` end it so once.
@MainActor
final class FakeController: Connection {
    var onStatus: ((Status) -> Void)?
    var onLost: ((Unreachable) -> Void)?
    private var status = Status(state: .off, fans: [FanStatus(actual: 1200, target: 1200, minimum: 1000, maximum: 4900)],
                                version: "0.1.0", build: "1", commit: "fake")
    private var chip = 58.0
    private var time = 0.0
    private var timer: Timer?

    /// What macOS might be measured to do on a Mac like this one: the minimum while cool, rising from about 68 °C
    /// to about 2,950 rpm by 100 °C, seen at most degrees from 38 to 101 °C.
    static let learned: Measured = {
        let typical = (38...101).map { degree -> Int? in
            guard degree % 7 != 3 else { return nil }
            let t = min(max((Double(degree) - 68) / 32, 0), 1)
            return Int(max(1000, 1000 + 1950 * t * t * (3 - 2 * t) + 12 * sin(Double(degree) * 1.7)).rounded())
        }
        return Measured(from: 38, typical: typical)
    }()

    /// A failed check's report, invented, in `FanCheck.report`'s shape.
    static let report = """
        Bluezone fan check 2: failed
        Step: Waiting for macOS to set the fan’s speed
        Reason: \(reason)

        Bluezone 0.1.0 (12, 4f2a9c1e7b30)
        Mac16,10, macOS Version 27.2.1 (Build 26C5044)

        Fans: 1
          fan 1  mode key F0Md, 1000 to 4900 rpm, mode 0, target 1915.5, actual 1912.0

        Log:
        \((1...24).map { "\($0) s  fan 1  mode \($0 < 6 || $0 > 12 ? 0 : 1), target \($0 < 7 ? 1315 : 1915.5), actual \($0 < 7 ? 1312 : min(1912, 1312 + ($0 - 6) * 190))" }.joined(separator: "\n"))
        """
    private static let reason = "macOS didn’t set the fan’s speed again. It runs at full speed until the Mac restarts."
    /// How the next check ends.
    private var outcome = CommandLine.arguments.last.flatMap(CheckStatus.State.init(rawValue:)) ?? .passed

    /// The check's steps, a tick each, then how it ends.
    private func check() {
        let steps = ["Taking the fan from macOS", "Speeding up the fan", "Handing the fan back to macOS"]
        let length = 20.0
        for second in 0...Int(length) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(second)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let done = Double(second) / length
                    self.status.state = done < 1 ? .checking : .off
                    self.status.check = done < 1
                        ? CheckStatus(state: .running, step: steps[min(Int(done * 3), 2)], progress: done) : Self.ended(self.outcome)
                    if done == 1 { self.outcome = .passed }
                    self.onStatus?(self.status)
                }
            }
        }
    }

    static func ended(_ state: CheckStatus.State) -> CheckStatus {
        switch state {
        case .failed:
            CheckStatus(state: .failed, step: "Waiting for macOS to set the fan’s speed", reason: reason, report: report)
        case .inconclusive: CheckStatus(state: .inconclusive, reason: "The Mac went to sleep during the check.")
        case .needed, .running, .passed: CheckStatus(state: state)
        }
    }

    func start() {
        status.check = CheckStatus(state: .needed)
        status.measured = [Self.learned]
        status.temperature = chip
        status.update = UpdateStatus(state: .current, checked: Date().timeIntervalSince1970)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        onStatus?(status)
    }

    private func tick() {
        time += 1
        guard var fan = status.fans.first else { return }
        // A load that swings between light and heavy over a few minutes; the heatsink follows it in about 20 s.
        let power = 18 + 22 * (1 + sin(time / 40)) + Double.random(in: -2...2)
        let airflow = 0.35 + 0.65 * (fan.actual ?? fan.minimum) / fan.maximum
        let settled = 24 + power * 0.94 / airflow
        chip += (settled - chip) / 20 + Double.random(in: -0.3...0.3)
        let want: Double
        if let curve = status.curve, status.state == .controlling || status.state == .acquiring {
            status.state = .controlling
            want = fan.rpm(at: curve.enforced(at: chip))
        } else {
            // macOS: the minimum until the chip is hot, then slowly more.
            want = min(max(fan.minimum, fan.minimum + (chip - 88) * 120), 0.62 * fan.maximum)
        }
        let actual = fan.actual ?? want
        fan.target = want
        fan.actual = actual + max(-0.008 * fan.maximum, min(0.16 * fan.maximum, want - actual)) + Double.random(in: -8...8)
        status.fans = [fan]
        status.temperature = chip
        onStatus?(status)
    }

    func send(_ request: Request, reply: @escaping @MainActor (Reply) -> Void) {
        var error: String?
        switch request {
        case .status, .subscribe: break
        case .setPreset(let preset):
            if preset == .custom && status.custom == nil { error = "There’s no custom curve yet." } else { status.preset = preset }
        case .setCurve(let curve):
            if let problem = curve.problem { error = problem } else {
                status.custom = curve
                status.preset = .custom
            }
        case .setUpdates(let mode): status.updates = mode
        case .update(let action):
            status.update = UpdateStatus(state: action == .install ? .installing : .checking)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    self?.status.update = UpdateStatus(state: action == .install ? .current : .available, commit: "0123456789ab")
                }
            }
        case .setNotify(let notify): status.notify = notify
        case .acknowledge(let id):
            for index in status.findings.indices where status.findings[index].id == id { status.findings[index].acknowledged = true }
        case .resetBaseline: status.findings = []
        case .check: check()
        case .delivered(let ids):
            for index in status.findings.indices where ids.contains(status.findings[index].id) { status.findings[index].delivered = true }
        }
        if error == nil, case .setPreset = request { status.state = status.preset == .off ? .off : .acquiring }
        if error == nil, case .setCurve = request { status.state = .acquiring }
        let answer = Reply(error: error, status: status)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { reply(answer) }
    }
}
#endif
