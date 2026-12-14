import Foundation

/// What drives the fans: macOS (`off`), a built-in curve, or the user's own. Built-in curves are constants, never
/// stored, so no edit can change them. DESIGN.md gives the reasons for each.
public enum Preset: String, Codable, CaseIterable, Sendable {
    case off
    case sustained
    case everyday
    case custom

    public var title: String {
        switch self {
        case .off: "Off"
        case .sustained: "24/7 Sustained Load"
        case .everyday: "Everyday"
        case .custom: "Custom"
        }
    }

    /// The built-in curve; `nil` for Off (macOS drives the fan) and Custom (the user's own, in `Config`).
    public var curve: Curve? {
        switch self {
        case .off, .custom: nil
        case .sustained: Self.sustainedCurve
        case .everyday: Self.everydayCurve
        }
    }

    /// For a Mac under high load around the clock: as cool as the fan can keep the die, at full speed from 88 °C,
    /// up from 27 % while cool.
    static let sustainedCurve = Curve([.init(60, 27), .init(75, 37), .init(80, 53), .init(85, 78), .init(88, 100)])

    /// For interactive and bursty use, where noise matters and load comes and goes: the same shape 5 °C warmer.
    static let everydayCurve = Curve([.init(65, 27), .init(80, 37), .init(85, 53), .init(90, 78), .init(93, 100)])
}
