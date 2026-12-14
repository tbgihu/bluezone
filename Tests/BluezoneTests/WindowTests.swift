import Foundation
import Testing
@testable import BluezoneCore

/// The chart's lines and legend, and the link to a new issue.
@Suite struct WindowTests {
    let custom = Curve([.init(50, 20), .init(90, 100)])
    let macOS = [CurvePoint(40.5, 20), CurvePoint(90.5, 55)]

    private func series(_ preset: Preset, curve: Curve? = nil, custom: Curve? = nil, macOS: [CurvePoint] = []) -> [Series] {
        Series.all(preset, curve: curve ?? preset.curve, custom: custom, macOS: macOS, over: 30...120)
    }

    @Test func bothPresetsAreAlwaysDrawn() {
        for preset in [Preset.off, .sustained, .everyday] {
            #expect(series(preset).map(\.title) == ["24/7 Sustained Load", "Everyday"])
            #expect(series(preset, custom: custom, macOS: macOS).map(\.title) == ["24/7 Sustained Load", "Everyday", "macOS", "Custom"])
        }
        #expect(series(.custom, curve: custom, custom: custom).map(\.title) == ["24/7 Sustained Load", "Everyday", "Custom"])
    }

    /// One line is the chosen one; with Off it is macOS's, once it is known.
    @Test func theChosenPresetsLineStandsOut() {
        #expect(series(.off).filter(\.chosen).isEmpty)
        #expect(series(.off, macOS: macOS).filter(\.chosen).map(\.title) == ["macOS"])
        for preset in [Preset.sustained, .everyday] {
            #expect(series(preset, custom: custom, macOS: macOS).filter(\.chosen).map(\.preset) == [preset])
        }
        #expect(series(.custom, curve: custom, custom: custom).filter(\.chosen).map(\.preset) == [.custom])
    }

    /// A Custom curve equal to a preset's is one line, not two on top of each other.
    @Test func aCurveIsDrawnOnce() {
        let sustained = Preset.sustained.curve!
        #expect(series(.everyday, custom: sustained).map(\.title) == ["24/7 Sustained Load", "Everyday"])
        #expect(series(.custom, curve: sustained, custom: sustained).map(\.title) == ["Everyday", "Custom, same as 24/7 Sustained Load"])
        // While the Custom curve is being edited, the edit is shown, not the saved one beside it.
        #expect(series(.custom, curve: sustained.moving(2, to: 80, 60), custom: custom).map(\.title)
            == ["24/7 Sustained Load", "Everyday", "Custom"])
    }

    @Test func aCurveIsLevelBeyondItsEnds() {
        let line = custom.line(over: 30...120)
        #expect(line == [.init(30, 20), .init(50, 20), .init(90, 100), .init(120, 100)])
        // Where a curve asks for less than the limit, the line is the limit's: what runs.
        let quiet = Curve([.init(50, 20), .init(85, 37)]).line(over: 30...120)
        #expect(quiet.contains(.init(95, 78)) && quiet.last == .init(120, 100))
        // macOS's line is drawn only where macOS was seen.
        let measured = series(.off, macOS: macOS).first(where: \.chosen)
        #expect(measured?.percent(at: 40) == nil && measured?.percent(at: 91) == nil)
        #expect(measured?.percent(at: 65.5) == 37.5)
    }

    /// The presets share their lowest speed and full speed: there, and only there, they take turns.
    @Test func linesThatCoincideShareAStretch() {
        let stretches = Stretch.split(series(.off))
        let shared = stretches.filter { $0.lines == [0, 1] }.map(\.points)
        #expect(shared.contains { $0.first == CurvePoint(30, 27) && $0.last == CurvePoint(60, 27) })
        #expect(shared.contains { $0.first == CurvePoint(93, 100) && $0.last == CurvePoint(120, 100) })
        #expect(shared.count == 2)
        // Alone, each line is whole between them.
        for line in [0, 1] {
            let alone = stretches.filter { $0.lines == [line] }
            #expect(alone.count == 1)
            #expect(alone.first?.points.first == CurvePoint(60, 27) && alone.first?.points.last == CurvePoint(93, 100))
        }
        #expect(Stretch.split([]).isEmpty)
    }

    private func body(_ issue: ReportLink) throws -> String {
        let items = try #require(URLComponents(url: issue.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["title", "body"])
        return try #require(items.last?.value)
    }

    @Test func anIssueHoldsTheReportAsItIs() throws {
        let report = "Fan 1 & 2: 100 % + more #1?\n  mode=1; 52.4 °C\n"
        let issue = ReportLink(report)
        #expect(!issue.cut)
        #expect(issue.url.absoluteString.hasPrefix("https://github.com/tbgihu/bluezone/issues/new?title="))
        #expect(!issue.url.absoluteString.contains("+"))
        #expect(try body(issue) == "```text\nFan 1 & 2: 100 % + more #1?\n  mode=1; 52.4 °C\n```\n")
    }

    @Test func aLongReportIsCutToFitALink() throws {
        let lines = (0..<500).map { "\($0) s: 1, 3200 rpm, 3188 rpm" }
        let issue = ReportLink(lines.joined(separator: "\n"))
        #expect(issue.cut)
        #expect(ReportLink.encoded(issue.url.absoluteString).count <= ReportLink.limit)
        let body = try body(issue)
        #expect(body.hasPrefix("```text\n0 s: 1") && body.hasSuffix("(The report goes on.)\n```\n"))
        // Even a single endless line leaves a link.
        #expect(ReportLink(String(repeating: "x", count: 20000)).cut)
    }
}
