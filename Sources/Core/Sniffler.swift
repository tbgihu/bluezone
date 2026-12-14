import Foundation

/// What sniffler found.
public enum FindingKind: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    /// Warmer per watt at the same fan speed and power than in the baseline (dust, paste, blocked airflow).
    case cooling
    /// Warmer at the same power on the same curve than in the baseline, by more than any room change explains.
    case warmer
    /// The fan follows its target less closely, or less smoothly (bearing wear, obstruction).
    case tracking
    /// The fan far below its target for minutes (fast path, not a trend).
    case stall
    /// The control temperature didn't move for 30 minutes while the power did.
    case stale
    /// A sensor's offset against the PMU die sensor changed at the same condition.
    case drift
    /// macOS slowing the chip for heat at a power level where it never did in the baseline.
    case pressure

    /// Daily evaluations that must agree before a finding is made. Pressure's trigger already spans a week.
    var persistence: Int { self == .pressure ? 1 : Sniffler.persistence }
}

/// A finding: reported once, shown until it clears.
public struct Finding: Codable, Equatable, Sendable {
    public var kind: FindingKind
    public var since: Date
    /// How large it is: a fraction for cooling and tracking, °C for warmer and drift.
    public var effect: Double
    /// The notification for it was posted.
    public var delivered = false
    /// Dismissed in the window: the line stays until it clears.
    public var acknowledged = false

    public init(kind: FindingKind, since: Date, effect: Double) {
        self.kind = kind
        self.since = since
        self.effect = effect
    }

    public var id: String { "\(kind.rawValue)-\(Int(since.timeIntervalSince1970))" }

    /// The window's sniffler line for it.
    public var text: String {
        let date = Format.day(since)
        return switch kind {
        case .cooling:
            "Cooling is weaker since \(date): the chip warms \(Format.percent(effect * 100)) more at the same fan speed and power. "
                + "Cleaning the fan and heatsink often helps."
        case .warmer:
            "The chip runs \(Format.temperature(effect)) warmer since \(date), at the same power and curve. "
                + "Cleaning the fan and heatsink often helps."
        case .tracking:
            "The fan follows its target less closely since \(date). It may be worn or blocked."
        case .stall:
            "The fan runs far below its target since \(date). It may be blocked or failing."
        case .stale:
            "The chip temperature reading is stuck since \(date)."
        case .drift:
            "A temperature sensor reads \(Format.temperature(abs(effect), digits: 1)) off the others since \(date)."
        case .pressure:
            "macOS slows the chip for heat since \(date), at a power where it didn’t before."
        }
    }
}

/// sniffler's lasting state: `history/sniffler.json`.
public struct SnifflerState: Codable, Equatable, Sendable {
    /// The first day (since 2020-01-01) of the baseline: the start of the history, or the day after Reset Baseline.
    public var baseline: Int?
    /// The last day aggregated into `days.bin`, and the last evaluated.
    public var aggregated: Int?
    public var evaluated: Int?
    /// Per daily detector: evaluations in a row that met its trigger, and that didn't.
    public var streaks: [FindingKind: Streak] = [:]
    public var findings: [Finding] = []

    public struct Streak: Codable, Equatable, Sendable {
        public var on = 0
        public var off = 0
        /// The first day of the current `on` run.
        public var since: Int?
    }

    public init() {}
}

/// The long-term trend detector. Everything it flags compares this Mac with its own baseline at the same operating
/// condition, needs both a significant shift (one-sided Mann-Whitney, p < 0.001) and a minimum effect, and holds
/// for 7 daily evaluations in a row. Time at maximum fan and absolute temperatures are never findings.
public struct Sniffler: Sendable {
    public var state: SnifflerState
    /// Minutes in a row meeting the live detectors' conditions, and not meeting them.
    private var stall = (on: 0, off: 0)
    private var stale = (on: 0, off: 0, powers: [Int]())

    public init(state: SnifflerState = SnifflerState()) { self.state = state }

    public static let baselineDays = 14
    public static let windowDays = 14
    public static let minimumRecent = 10
    public static let recentSpan = 28
    public static let persistence = 7
    public static let significance = 0.001
    /// The room may change this much between the baseline and now without a reference temperature (the research's
    /// 18 to 25 °C room, and a margin): a finding must exceed what it could explain.
    public static let roomSwing = 10.0

    // MARK: - Daily

    /// Evaluates every day after the last evaluated (from the baseline's first, the first time) up to `day`, in
    /// order, from the day records. `fan` is fan 0. Returns the new findings.
    public mutating func evaluate(through day: Int, days: [DayRecord], fan: Fan?) -> [Finding] {
        if state.baseline == nil, let first = days.map({ Int($0.day) }).min() { state.baseline = first }
        guard let baseline = state.baseline else { return [] }
        let first = max((state.evaluated ?? baseline - 1) + 1, baseline)
        guard first <= day else { return [] }
        let series = Series.all(days.filter { (baseline...day).contains(Int($0.day)) })
        var new: [Finding] = []
        for today in first...day {
            let verdicts: [(FindingKind, Double?)] = [
                (.cooling, series.cooling(today: today)),
                (.drift, series.drift(today: today)),
                (.pressure, series.pressure(today: today)),
                (.tracking, fan.flatMap { series.tracking(today: today, fan: $0) }),
                (.warmer, series.warmer(today: today)),
            ]
            for (kind, effect) in verdicts {
                if let finding = record(kind, effect: effect, day: today) { new.append(finding) }
            }
            state.evaluated = today
        }
        return new
    }

    /// One evaluation's verdict for a daily detector: a new finding after enough in a row, a clearing after 7 that
    /// didn't meet the trigger.
    private mutating func record(_ kind: FindingKind, effect: Double?, day: Int) -> Finding? {
        var streak = state.streaks[kind] ?? SnifflerState.Streak()
        defer { state.streaks[kind] = streak }
        let active = state.findings.contains { $0.kind == kind }
        guard let effect else {
            streak.on = 0
            streak.since = nil
            if active {
                streak.off += 1
                if streak.off >= Self.persistence { state.findings.removeAll { $0.kind == kind }; streak.off = 0 }
            }
            return nil
        }
        streak.off = 0
        streak.on += 1
        if streak.since == nil { streak.since = day }
        guard !active, streak.on >= kind.persistence else { return nil }
        let finding = Finding(kind: kind, since: Self.date(ofDay: streak.since!), effect: effect)
        state.findings.append(finding)
        return finding
    }

    // MARK: - Live

    /// The live detectors, on each minute record: a stalled fan within 3 minutes, a stale sensor within 30. Each
    /// clears after an hour without its condition. Returns a new finding.
    public mutating func observe(_ minute: MinuteRecord, fan: Fan?) -> Finding? {
        guard minute.state != 3 else { return nil }
        let time = Date(timeIntervalSince1970: TimeInterval(minute.minute) * 60)
        var new: Finding?
        if let fan, let target = minute.fanTarget, let actual = minute.fanActual, target >= fan.minimum,
           actual < 0.1 * target {
            stall = (stall.on + 1, 0)
            if stall.on >= 3 { new = live(.stall, since: time - 120, effect: 1 - actual / target) }
        } else {
            stall = (0, stall.off + 1)
            if stall.off >= 60 { state.findings.removeAll { $0.kind == .stall } }
        }
        if minute.valid > 0, minute.changes == 0, let power = minute.power {
            stale.on += 1
            stale.off = 0
            stale.powers = (stale.powers + [Int(power / DayRecord.powerBinWidth)]).suffix(30)
            if stale.on >= 30, Set(stale.powers).count >= 2 { new = live(.stale, since: time - 29 * 60, effect: 0) ?? new }
        } else {
            stale = (0, stale.off + 1, [])
            if stale.off >= 60 { state.findings.removeAll { $0.kind == .stale } }
        }
        return new
    }

    private mutating func live(_ kind: FindingKind, since: Date, effect: Double) -> Finding? {
        guard !state.findings.contains(where: { $0.kind == kind }) else { return nil }
        let finding = Finding(kind: kind, since: since, effect: effect)
        state.findings.append(finding)
        return finding
    }

    // MARK: - From the window

    /// Starts a new baseline the day after `day` (after cleaning or repasting) and drops every finding.
    public mutating func resetBaseline(day: Int) {
        state.baseline = day + 1
        state.evaluated = day
        state.streaks = [:]
        state.findings = []
    }

    public mutating func acknowledge(_ id: String) {
        for index in state.findings.indices where state.findings[index].id == id {
            state.findings[index].acknowledged = true
            state.findings[index].delivered = true
        }
    }

    public mutating func delivered(_ ids: [String]) {
        for index in state.findings.indices where ids.contains(state.findings[index].id) {
            state.findings[index].delivered = true
        }
    }

    /// Noon UTC of a day since 2020-01-01, which is that day in every time zone within 12 hours of UTC.
    public static func date(ofDay day: Int) -> Date { Date(timeIntervalSince1970: (TimeInterval(day + 18262) + 0.5) * 86400) }
    public static func day(of date: Date) -> Int { Int((date.timeIntervalSince1970 / 86400).rounded(.down)) - 18262 }
}
