import AppKit

/// The chart's colours, for the window's panel in light and dark. Each line keeps its own whatever is chosen. They
/// were chosen together with a validator: every two of them, the dot's gold included, are told apart with full
/// colour vision (OKLab ΔE 15 or more) and with any of the three colour blindnesses (8 or more, simulated at full
/// severity), and each is 3:1 or more on the panel, the axes' ink 4.5:1 or more (WCAG). macOS's is grey, as it is the
/// one curve that isn't Bluezone's. The dashes tell the lines apart without colour (`LineStyle`).
@MainActor
enum Palette {
    static let blue = pair(0x007AFF, 0x0A84FF)
    /// The operating point. Gold is too light for a light panel, so the dot has a darker edge, and its guides take it.
    static let gold = pair(0xF0A800, 0xFFB300)
    static let goldEdge = pair(0xA86A00, 0xFFB300)
    private static let teal = pair(0x147D6E, 0x50DCAA)
    private static let magenta = pair(0xC724B1, 0xEF73CD)
    private static let grey = pair(0x48484C, 0x8E8E93)

    static func color(_ preset: Preset) -> NSColor {
        switch preset {
        case .off: grey
        case .sustained: blue
        case .everyday: teal
        case .custom: magenta
        }
    }

    /// Secondary text: the axes, the captions, the state line and the lines under a control. The system's secondary
    /// label colour is 3.9:1 on a light window, under the 4.5:1 text needs, so a touch darker.
    static let ink = NSColor(name: nil) { appearance in
        let high = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) != nil
        return dark(appearance) ? .white.withAlphaComponent(high ? 0.8 : 0.6) : .black.withAlphaComponent(high ? 0.8 : 0.6)
    }

    nonisolated static func dark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = self.dark(appearance) ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }
}

/// What a notice or the state light means, and its colour: the symbol, the light, and the panel's tint
/// (`Panel.tint`). In dark the system's colours; in light the deeper ones macOS uses for more contrast, as the
/// system's orange and grey are under 3:1 on their own panel. `ContrastTests` checks every one against its panel and
/// the window, light and dark: 3:1 for the symbol, 4.5:1 for the text on the panel.
@MainActor
enum Tone: CaseIterable {
    /// Bluezone at work: the fan check, a controller driving the fans.
    case accent
    /// Something to do: a problem, a failed check, a finding.
    case attention
    /// A refusal, or a Mac Bluezone can't drive.
    case failure
    /// Nothing to do: macOS drives the fans, a check that didn't finish, a step on its way.
    case neutral
    /// Seen and dismissed: an acknowledged finding.
    case quiet

    var color: NSColor {
        switch self {
        case .accent: Palette.blue
        case .attention: Self.orange
        case .failure: Self.red
        case .neutral: Self.grey
        case .quiet: Palette.ink
        }
    }

    /// How much of its colour a notice's panel takes, over the window's background.
    static let panel: CGFloat = 0.12

    private static let orange = Palette.pair(0xC45C00, 0xFF9F0A)
    private static let red = Palette.pair(0xD70015, 0xFF453A)
    private static let grey = Palette.pair(0x6E6E73, 0x8E8E93)
}
