import Foundation

/// How values and states are written, everywhere.
public enum Format {
    /// "84 °C".
    public static func temperature(_ value: Double, digits: Int = 0) -> String {
        "\(value.formatted(.number.precision(.fractionLength(digits)))) °C"
    }

    /// "3,820 rpm".
    public static func rpm(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)))) rpm"
    }

    /// "78 %".
    public static func percent(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)))) %"
    }

    /// "33.5 W".
    public static func watts(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) W"
    }

    /// "12 Dec 2026".
    public static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// The window's state line: who drives the fans, and why when it isn't the one chosen.
    public static func state(_ status: Status) -> String {
        let fans = status.fans.count > 1 ? "fans" : "fan"
        switch status.state {
        case .off, .asleep, .stopped: return "macOS is controlling the \(fans)."
        case .acquiring: return "Bluezone is taking over the \(fans)…"
        case .checking: return "Bluezone is checking the \(fans)…"
        case .controlling: return "Bluezone is controlling the \(fans)."
        case .unsupported: return status.reason ?? "Bluezone can’t control this Mac’s \(fans)."
        case .held:
            let why = switch status.reason.flatMap(HoldReason.init(rawValue:)) {
            case .sensor: "the temperature can’t be read"
            case .rejected: "the Mac refused Bluezone’s commands"
            case .reclaimed: "something else is changing the \(fans)"
            case .fan: "the \(fans) didn’t follow the target"
            case .crashloop: "Bluezone kept restarting"
            case .check: ""                                          // the window's fan check says it
            case .config, nil: "the settings couldn’t be read. Choose a preset"
            }
            let retry = status.retry.map { " Retrying at \($0.formatted(date: .omitted, time: .shortened))." } ?? ""
            return "macOS is controlling the \(fans)\(why.isEmpty ? "" : ": \(why)").\(retry)"
        }
    }
}
