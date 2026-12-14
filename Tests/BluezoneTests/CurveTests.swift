import Foundation
import Testing
@testable import BluezoneCore

@Suite struct CurveTests {
    let curve = Curve([.init(60, 27), .init(75, 37), .init(80, 53), .init(85, 78), .init(88, 100)])

    @Test func interpolatesBetweenPoints() {
        #expect(curve.percent(at: 60) == 27)
        #expect(curve.percent(at: 82.5) == 65.5)
        #expect(curve.percent(at: 88) == 100)
    }

    @Test func isFlatBeyondItsEnds() {
        #expect(curve.percent(at: 20) == 27)
        #expect(curve.percent(at: 130) == 100)
    }

    @Test func percentOfEachFansOwnMaximum() {
        let fan = Fan(index: 0, mode: "F0Md", minimum: 1000, maximum: 4900)
        #expect(fan.clamp(curve.percent(at: 85) / 100 * fan.maximum) == 3822)
        // Never below the fan's own minimum, whatever the curve asks.
        #expect(fan.clamp(Curve([.init(60, 0), .init(80, 100)]).percent(at: 40) / 100 * fan.maximum) == 1000)
    }

    @Test func storedAsPairs() throws {
        let data = try JSONEncoder().encode(curve)
        #expect(String(decoding: data, as: UTF8.self) == "[[60,27],[75,37],[80,53],[85,78],[88,100]]")
        #expect(try JSONDecoder().decode(Curve.self, from: data) == curve)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Curve.self, from: Data("[[60,27,1]]".utf8)) }
    }

    @Test func validCurvesPass() {
        #expect(curve.problem == nil)
        #expect(Curve([.init(30, 0), .init(110, 100)]).problem == nil)
        // As steep as allowed.
        #expect(Curve([.init(70, 0), .init(75, 100)]).problem == nil)
    }

    /// Hotter is never quieter, points are in range and apart, and no curve is steep enough to make the fan hunt.
    @Test(arguments: [
        [CurvePoint(60, 27)],
        (0..<9).map { CurvePoint(Double(40 + $0 * 5), 50) },
        [CurvePoint(60, 50), CurvePoint(70, 40)],
        [CurvePoint(60, 30), CurvePoint(60.5, 40)],
        [CurvePoint(29, 30), CurvePoint(60, 40)],
        [CurvePoint(60, 30), CurvePoint(111, 40)],
        [CurvePoint(60, -1), CurvePoint(70, 40)],
        [CurvePoint(60, 30), CurvePoint(70, 101)],
        [CurvePoint(60, 0), CurvePoint(64, 100)],
        [CurvePoint(.nan, 0), CurvePoint(62, 100)],
    ])
    func invalidCurvesAreRefused(_ points: [CurvePoint]) {
        #expect(Curve(points).problem != nil)
    }
}

/// The limit: what every curve is held to, and how it is drawn.
@Suite struct LimitTests {
    @Test func itIsACurveUnderBothPresets() {
        #expect(Curve.limit.problem == nil)
        #expect(Curve.limit.percent(at: 98) == 100)
        for preset in [Preset.sustained, .everyday] {
            for tenth in 200...1300 {
                #expect(preset.curve!.percent(at: Double(tenth) / 10) >= Curve.limit.percent(at: Double(tenth) / 10))
            }
            #expect(preset.curve!.enforced == preset.curve! && preset.curve!.lifted == preset.curve!)
        }
    }

    /// What is drawn is what runs, for any curve: its corners give the enforced percent everywhere between them.
    @Test func theLineDrawnIsWhatRuns() {
        var random = SplitMix(seed: 11)
        for _ in 0..<300 {
            var temperature = random.uniform(30...50), percent = random.uniform(0...30)
            var points: [CurvePoint] = []
            for _ in 0..<(2 + random.pick(7)) where temperature <= 110 {
                points.append(CurvePoint(temperature, percent))
                temperature += random.uniform(1...20)
                percent = min(100, percent + random.uniform(0...20))
            }
            let curve = Curve(points)
            guard curve.problem == nil else { continue }
            for tenth in 300...1200 {
                let temperature = Double(tenth) / 10
                #expect(abs(curve.enforced.percent(at: temperature) - max(curve.percent(at: temperature), Curve.limit.percent(at: temperature))) < 1e-9)
            }
            #expect(curve.lifted.problem == nil)
            #expect(curve.lifted.points.allSatisfy { $0.percent >= Curve.limit.percent(at: $0.temperature) })
        }
    }
}

@Suite struct PresetTests {
    @Test func builtInCurvesAreValid() throws {
        for preset in [Preset.sustained, .everyday] {
            let curve = try #require(preset.curve)
            #expect(curve.problem == nil)
            #expect(curve.points.first?.percent == 27)
            #expect(curve.points.last?.percent == 100)
        }
    }

    /// The research's sustained target: at most 85 °C ideally, the whole band's top (88 °C) defended with all the
    /// airflow there is.
    @Test func sustainedDefendsTheResearchBand() throws {
        let curve = try #require(Preset.sustained.curve)
        #expect(curve.percent(at: 85) == 78)
        #expect(curve.percent(at: 88) == 100)
        #expect(curve.percent(at: 60) == 27)
    }

    @Test func everydayIsSustainedFiveDegreesWarmer() throws {
        let sustained = try #require(Preset.sustained.curve), everyday = try #require(Preset.everyday.curve)
        for t in stride(from: 40.0, through: 100, by: 0.5) {
            #expect(abs(everyday.percent(at: t + 5) - sustained.percent(at: t)) < 1e-9)
        }
    }

    @Test func offAndCustomHaveNoBuiltInCurve() {
        #expect(Preset.off.curve == nil)
        #expect(Preset.custom.curve == nil)
        #expect(Preset.allCases.map(\.title) == ["Off", "24/7 Sustained Load", "Everyday", "Custom"])
    }

    /// Editing a curve makes it the user's own; the built-in one stays as it is and can be chosen again.
    @Test func builtInsAreNeverOverwritten() throws {
        let original = try #require(Preset.sustained.curve)
        var config = Config()
        config.preset = .sustained
        var edited = original
        edited.points[3].percent = 60
        config.custom = edited
        config.preset = .custom
        #expect(config.curve == edited)
        #expect(Preset.sustained.curve == original)
        config.preset = .sustained
        #expect(config.curve == original)
        #expect(config.custom == edited)
    }
}
