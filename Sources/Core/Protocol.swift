import Foundation

/// The controller's XPC interface, as the app and the controller both see it. Messages are XPC dictionaries with
/// `v` (int64, `Wire.version`) and `body` (data: the JSON of a `Request`, or of a `Reply`). The controller answers
/// only a client that meets the code requirement written at install, and changes nothing for one that isn't in the
/// admin group (`Request.mutates`).
public enum Wire {
    /// The Mach service.
    public static let service = Paths.controller
    public static let version: Int64 = 1
    public static let versionKey = "v"
    public static let bodyKey = "body"

    public static func encode(_ value: some Encodable) -> Data { try! JSONEncoder().encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}

/// What the app asks.
public enum Request: Equatable, Sendable {
    /// The status now.
    case status
    /// The status now, then once a tick until the connection closes.
    case subscribe
    /// Off hands the fans to macOS; a built-in preset or Custom takes them.
    case setPreset(Preset)
    /// Saves the user's own curve and chooses Custom. Built-in presets never change.
    case setCurve(Curve)
    case setUpdates(UpdateMode)
    /// Check Now, or Install Update.
    case update(UpdateRequest)
    case setNotify(Bool)
    /// Dismisses a sniffler finding's notification; its line stays until it clears.
    case acknowledge(String)
    /// After cleaning or repasting: a new baseline, and no findings.
    case resetBaseline
    /// The app posted these findings' notifications (and `CheckStatus.noticeID`, the fan check's).
    case delivered([String])
    /// Runs the fan check now, whatever it found before (`CheckStatus`).
    case check

    /// Whether only an administrator may ask it.
    public var mutates: Bool {
        switch self {
        case .status, .subscribe, .delivered: false
        default: true
        }
    }
}

extension Request: Codable {
    private enum CodingKeys: String, CodingKey { case op, preset, points, mode, action, notify, id, ids }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self = switch try values.decode(String.self, forKey: .op) {
        case "status": .status
        case "subscribe": .subscribe
        case "setPreset": .setPreset(try values.decode(Preset.self, forKey: .preset))
        case "setCurve": .setCurve(try values.decode(Curve.self, forKey: .points))
        case "setUpdates": .setUpdates(try values.decode(UpdateMode.self, forKey: .mode))
        case "update": .update(try values.decode(UpdateRequest.self, forKey: .action))
        case "setNotify": .setNotify(try values.decode(Bool.self, forKey: .notify))
        case "acknowledge": .acknowledge(try values.decode(String.self, forKey: .id))
        case "resetBaseline": .resetBaseline
        case "delivered": .delivered(try values.decode([String].self, forKey: .ids))
        case "check": .check
        case let op: throw DecodingError.dataCorruptedError(forKey: .op, in: values, debugDescription: "unknown op \(op)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .status: try values.encode("status", forKey: .op)
        case .subscribe: try values.encode("subscribe", forKey: .op)
        case .setPreset(let preset):
            try values.encode("setPreset", forKey: .op)
            try values.encode(preset, forKey: .preset)
        case .setCurve(let curve):
            try values.encode("setCurve", forKey: .op)
            try values.encode(curve, forKey: .points)
        case .setUpdates(let mode):
            try values.encode("setUpdates", forKey: .op)
            try values.encode(mode, forKey: .mode)
        case .update(let action):
            try values.encode("update", forKey: .op)
            try values.encode(action, forKey: .action)
        case .setNotify(let notify):
            try values.encode("setNotify", forKey: .op)
            try values.encode(notify, forKey: .notify)
        case .acknowledge(let id):
            try values.encode("acknowledge", forKey: .op)
            try values.encode(id, forKey: .id)
        case .resetBaseline: try values.encode("resetBaseline", forKey: .op)
        case .delivered(let ids):
            try values.encode("delivered", forKey: .op)
            try values.encode(ids, forKey: .ids)
        case .check: try values.encode("check", forKey: .op)
        }
    }
}

/// The controller's answer to a request, and each status event of a subscription.
public struct Reply: Codable, Equatable, Sendable {
    /// `nil` when the request was carried out; else why not, in words.
    public var error: String?
    public var status: Status?

    public init(error: String? = nil, status: Status? = nil) {
        self.error = error
        self.status = status
    }
}

/// What macOS typically runs one fan at on this Mac (`MacOSLine`), for the window's line: an entry a degree of the
/// control temperature from `from` °C, in rpm, `nil` where macOS wasn't seen enough (0 is a target of 0 rpm). Empty
/// until it was anywhere.
public struct Measured: Codable, Equatable, Sendable {
    public var from: Int
    public var typical: [Int?]

    public init(from: Int, typical: [Int?]) {
        self.from = from
        self.typical = typical
    }
}

/// The fan check: whether this Mac's fans take Bluezone's commands and go back to macOS, proven before Bluezone may
/// take them. The controller runs it (`Request.check`, or by itself after a macOS update); no preset takes a fan
/// without a pass for this version of the check, this model and this macOS build.
public struct CheckStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Never passed on this Mac and macOS build.
        case needed
        case running
        case passed
        /// A step found that Bluezone mustn't drive this Mac's fans: `reason` says what, `report` has the details.
        case failed
        /// It couldn't tell, and no pass stands (interrupted, Off chosen, something else on the fan, too little headroom): not a
        /// failure, and it can be run again. `reason` says why.
        case inconclusive
    }

    public var state: State
    /// What it is doing now, in words, while running; the step it failed at, when failed.
    public var step: String?
    /// How far it is, 0 to 1, while running.
    public var progress: Double?
    public var reason: String?
    /// When failed: everything a bug report needs, as plain text, and nothing that identifies the Mac or its owner.
    public var report: String?
    /// The text of a notification to post: a check the controller ran by itself failed, or too many were cut short
    /// for it to go on by itself, and the owner hasn't been told. The app posts it, then says so with
    /// `Request.delivered([CheckStatus.noticeID])`.
    public var notice: String?

    public static let noticeID = "check"

    public init(state: State, step: String? = nil, progress: Double? = nil, reason: String? = nil, report: String? = nil,
                notice: String? = nil) {
        self.state = state
        self.step = step
        self.progress = progress
        self.reason = reason
        self.report = report
        self.notice = notice
    }
}

/// Everything the window shows.
public struct Status: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case off, acquiring, controlling, held, asleep, stopped, unsupported
        /// The fan check is running (`check`): it takes one fan at a time and hands it back.
        case checking
    }

    public var state: State
    /// A `HoldReason` when held; the reason in words when unsupported.
    public var reason: String?
    /// When control is tried again, when held.
    public var retry: Date?
    /// `true` while a fan isn't verifiably back at mode 0 although macOS should have it: the controller writes mode 0
    /// every tick until it is.
    public var unreleased: Bool?
    /// Per fan, what macOS typically runs it at on this Mac; `nil` from a controller that doesn't say.
    public var measured: [Measured]?
    /// The fan check; `nil` on a Mac Bluezone can't drive, and from a controller without one.
    public var check: CheckStatus?
    public var preset: Preset
    public var custom: Curve?
    /// The control temperature, filtered as the curve sees it, °C.
    public var temperature: Double?
    public var ssd: Double?
    public var fans: [FanStatus]
    public var findings: [Finding]
    public var notify: Bool
    public var updates: UpdateMode
    public var update: UpdateStatus?
    /// The controller's version, build number and commit.
    public var version: String
    public var build: String
    public var commit: String

    public init(state: State, reason: String? = nil, retry: Date? = nil, preset: Preset = .off, custom: Curve? = nil,
                temperature: Double? = nil, ssd: Double? = nil, fans: [FanStatus] = [], findings: [Finding] = [],
                notify: Bool = true, updates: UpdateMode = .automatic, update: UpdateStatus? = nil,
                version: String = "", build: String = "", commit: String = "") {
        self.state = state
        self.reason = reason
        self.retry = retry
        self.preset = preset
        self.custom = custom
        self.temperature = temperature
        self.ssd = ssd
        self.fans = fans
        self.findings = findings
        self.notify = notify
        self.updates = updates
        self.update = update
        self.version = version
        self.build = build
        self.commit = commit
    }

    /// The state of a supervisor, for the wire.
    public init(_ state: SupervisorState) {
        switch state {
        case .off: self.init(state: .off)
        case .checking: self.init(state: .checking)
        case .acquiring: self.init(state: .acquiring)
        case .controlling: self.init(state: .controlling)
        case .held(let reason, let until): self.init(state: .held, reason: reason.rawValue, retry: until)
        case .asleep: self.init(state: .asleep)
        case .stopped: self.init(state: .stopped)
        }
    }
}

/// One fan in the status, rpm.
public struct FanStatus: Codable, Equatable, Sendable {
    public var actual: Double?
    public var target: Double?
    public var minimum: Double
    public var maximum: Double
    /// The fan's mode as last read: 1 while Bluezone holds it, 0 while macOS drives it. So the window says macOS
    /// drives a fan only once the fan itself says so.
    public var mode: UInt8?

    public init(actual: Double?, target: Double?, minimum: Double, maximum: Double, mode: UInt8? = nil) {
        self.actual = actual
        self.target = target
        self.minimum = minimum
        self.maximum = maximum
        self.mode = mode
    }
}
