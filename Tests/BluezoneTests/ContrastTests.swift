import AppKit
import Testing
@testable import BluezoneCore

/// The window's words and symbols are readable, light and dark (WCAG AA): text 4.5:1 or more, a symbol or light
/// 3:1, on the window and on each notice's tinted panel.
@MainActor @Suite struct ContrastTests {
    private typealias RGB = (red: Double, green: Double, blue: Double)

    private let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    /// `color` as drawn over `background` in `appearance`.
    private func resolve(_ color: NSColor, over background: RGB, in appearance: NSAppearance.Name,
                         alpha: CGFloat = 1) -> RGB {
        var rgb: RGB = (0, 0, 0)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            let a = Double(c.alphaComponent * alpha)
            rgb = (Double(c.redComponent) * a + background.red * (1 - a),
                   Double(c.greenComponent) * a + background.green * (1 - a),
                   Double(c.blueComponent) * a + background.blue * (1 - a))
        }
        return rgb
    }

    private func luminance(_ c: RGB) -> Double {
        let linear = { (v: Double) in v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    private func ratio(_ a: RGB, _ b: RGB) -> Double {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func theRatioIsWCAGs() {
        #expect(abs(ratio((0, 0, 0), (1, 1, 1)) - 21) < 0.001)
        #expect(abs(ratio((1, 1, 1), (1, 1, 1)) - 1) < 0.001)
    }

    @Test func secondaryTextIsReadableOnTheWindow() {
        for appearance in appearances {
            let window = resolve(.windowBackgroundColor, over: (1, 1, 1), in: appearance)
            for (name, color) in [("label", NSColor.labelColor), ("ink", Palette.ink)] {
                let text = resolve(color, over: window, in: appearance)
                #expect(ratio(text, window) >= 4.5, "\(name), \(appearance.rawValue)")
            }
        }
    }

    @Test func everyNoticeIsReadableOnItsPanel() {
        for appearance in appearances {
            let window = resolve(.windowBackgroundColor, over: (1, 1, 1), in: appearance)
            for tone in Tone.allCases {
                let panel = resolve(tone.color, over: window, in: appearance, alpha: Tone.panel)
                let what = "\(tone), \(appearance.rawValue)"
                for color in [NSColor.labelColor, Palette.ink] {
                    #expect(ratio(resolve(color, over: panel, in: appearance), panel) >= 4.5, "text, \(what)")
                }
                #expect(ratio(resolve(tone.color, over: panel, in: appearance), panel) >= 3, "symbol, \(what)")
                #expect(ratio(resolve(tone.color, over: window, in: appearance), window) >= 3, "light, \(what)")
            }
        }
    }
}
