import Foundation

/// What the window shows, apart from how it is drawn: the presets' words, the fans' readings and the update
/// button. Here so it is tested without AppKit.
extension Preset {
    /// The line under the preset choice: what it is for (DESIGN.md, "Presets").
    public var summary: String {
        switch self {
        case .off: "Apple’s own control: quiet first."
        case .sustained: "For full load around the clock. Full speed from 88 °C."
        case .everyday: "For everyday use. 5 °C warmer than 24/7, and quieter."
        case .custom: "Drag a point to move it, click the line to add one, press Delete to remove it."
        }
    }
}

extension FanStatus {
    /// The fan's speed now, as a percent of its maximum.
    public var percent: Double? { actual.map { $0 / maximum * 100 } }

    /// The speed a curve's `percent` asks of this fan: never below its minimum or above its maximum.
    public func rpm(at percent: Double) -> Double { min(max(percent / 100 * maximum, minimum), maximum) }
}

extension Status {
    /// The curve the fans follow, or would once taken: `nil` when macOS drives them by choice (Off).
    public var curve: Curve? { preset == .custom ? custom : preset.curve }

    /// Without its readings: they are old once the controller stops answering.
    public var unread: Status {
        var status = self
        status.temperature = nil
        for index in status.fans.indices { status.fans[index].actual = nil }
        return status
    }

    /// Whether the window can change anything: the controller runs on a Mac it can drive.
    public var adjustable: Bool { state != .unsupported }

    /// Whether macOS should be driving the fans by the state, while the controller hasn't verified the release
    /// (`unreleased`) or a fan still reads Bluezone's mode: just after a release, until the next reading, or a
    /// release that failed.
    public var handingBack: Bool {
        [.off, .held, .asleep, .stopped].contains(state) && (unreleased == true || fans.contains { ($0.mode ?? 0) != 0 })
    }
}

extension UpdatePolicy {
    /// The window's one update button: Install Update when a newer version was found or built, none while the
    /// updater is at work, else Check Now.
    public static func action(_ status: UpdateStatus?) -> UpdateRequest? {
        switch status?.state {
        case .available, .ready: .install
        case .checking, .preparing, .installing: nil
        case nil, .current, .offline, .diverged, .unsigned, .failed, .restored: .check
        }
    }
}

extension Measured {
    /// The degrees macOS was seen at enough, and what it typically ran the fan at there, rpm.
    public var seen: [(degree: Int, rpm: Int)] {
        typical.indices.compactMap { index in typical[index].map { (from + index, $0) } }
    }
}
