import Foundation
import Testing
@testable import BluezoneCore

/// Shaping a curve in the window, and what the window shows.
@Suite struct EditingTests {
    let curve = Preset.sustained.curve!

    @Test func aDraggedPointLandsOnHalfDegreesAndPercents() {
        #expect(curve.moving(2, to: 79.4, 50.6).points[2] == CurvePoint(79.5, 50.5))
        // With Option, on tenths.
        #expect(curve.moving(2, to: 79.43, 50.67, step: Curve.fineStep).points[2] == CurvePoint(79.4, 50.7))
    }

    @Test func tenthsStayOneDegreeApart() {
        // 72.3 − 71.3 is a hair under 1 in Doubles: still 1 °C apart, and a point can be moved right up to it.
        let tenths = Curve([.init(60, 20), .init(71.3, 30), .init(72.3, 40), .init(90, 100)])
        #expect(tenths.problem == nil)
        let moved = tenths.moving(2, to: 71.5, 40, step: Curve.fineStep)
        #expect(moved.points[2] == CurvePoint(72.3, 40))
        #expect(moved.problem == nil)
    }

    @Test func aPointStaysBetweenItsNeighbours() {
        // Past the next point's temperature: 1 °C before it. Above it: no higher than it.
        #expect(curve.moving(1, to: 95, 37).points[1] == CurvePoint(79, 37))
        #expect(curve.moving(1, to: 75, 90).points[1] == CurvePoint(75, 53))
        // The ends stay within 30 to 110 °C, and between the limit and 100 %.
        #expect(curve.moving(0, to: 10, -20).points[0] == CurvePoint(30, 20))
        #expect(curve.moving(4, to: 140, 130).points[4] == CurvePoint(110, 100))
    }

    /// A point stops at the limit, whichever way it is dragged there, on a whole tenth that isn't below it.
    @Test func aPointIsNeverBelowTheLimit() {
        let gentle = Curve([.init(50, 30), .init(80, 40), .init(100, 100)])
        #expect(gentle.moving(1, to: 80, 10).points[1] == CurvePoint(80, 31.4))
        #expect(gentle.moving(1, to: 92, 40).points[1] == CurvePoint(92, 63))
        // A point added where the curve itself is below it lands on the line drawn there.
        let added = Curve([.init(50, 20), .init(85, 37), .init(110, 100)]).adding(at: 95)
        #expect(added?.curve.points[2] == CurvePoint(95, 78))
    }

    @Test func aPointIsNeverSteeperThanAllowed() {
        // 75 °C to 80 °C may rise 100 %, but 85 °C's 78 % leaves at most 20 % per °C from 80 °C on.
        let moved = curve.moving(2, to: 84, 30)
        #expect(moved.problem == nil)
        #expect(moved.points[2] == CurvePoint(84, 58))
    }

    /// Wherever points are dragged, in any order, the curve stays one the controller accepts.
    @Test func everyEditKeepsTheCurveValid() {
        var generator = SystemRandomNumberGenerator()
        for preset in [Preset.sustained, .everyday] {
            var edited = preset.curve!
            for _ in 0..<5000 {
                let index = Int.random(in: edited.points.indices, using: &generator)
                switch Int.random(in: 0..<10, using: &generator) {
                case 0:
                    if let added = edited.adding(at: .random(in: 20...120, using: &generator)) { edited = added.curve }
                case 1:
                    if let removed = edited.removing(index) { edited = removed }
                default:
                    let step = Bool.random(using: &generator) ? Curve.step : Curve.fineStep
                    edited = edited.moving(index, to: .random(in: 20...120, using: &generator), .random(in: -10...110, using: &generator),
                                           step: step)
                }
                #expect(edited.problem == nil)
                #expect(edited.points.allSatisfy { $0.percent >= Curve.limit.percent(at: $0.temperature) - 1e-6 })
                // Every value is a whole number of tenths, as the window shows it.
                #expect(edited.points.allSatisfy { $0.temperature == Curve.tenths($0.temperature) && $0.percent == Curve.tenths($0.percent) })
            }
        }
    }

    @Test func aPointIsAddedOnTheCurve() throws {
        let added = try #require(curve.adding(at: 82.4))
        #expect(added.index == 3)
        #expect(added.curve.points[3] == CurvePoint(82.5, 65.5))
        // Between grid steps, the curve's percent to the nearest tenth.
        #expect(curve.adding(at: 76.5)?.curve.points[2] == CurvePoint(76.5, 41.8))
        #expect(added.curve.points.count == 6)
        // Beyond the ends, at the end's percent.
        #expect(curve.adding(at: 40)?.curve.points.first == CurvePoint(40, 27))
    }

    @Test func pointsAreAddedOnlyWhereThereIsRoom() {
        #expect(curve.adding(at: 75.3) == nil)
        let full = Curve((0..<8).map { CurvePoint(Double(40 + 5 * $0), Double(10 * $0)) })
        #expect(full.problem == nil)
        #expect(full.adding(at: 100) == nil)
    }

    @Test func aCurveKeepsTwoPoints() {
        let two = Curve([.init(60, 30), .init(90, 100)])
        #expect(two.removing(0) == nil)
        #expect(curve.removing(2)?.points.map(\.temperature) == [60, 75, 85, 88])
    }

    @Test func theStatusNamesTheCurveInEffect() {
        let custom = Curve([.init(50, 20), .init(90, 100)])
        #expect(Status(state: .off).curve == nil)
        #expect(Status(state: .controlling, preset: .everyday, custom: custom).curve == Preset.everyday.curve)
        #expect(Status(state: .controlling, preset: .custom, custom: custom).curve == custom)
        #expect(!Status(state: .unsupported).adjustable)
    }

    /// The window says macOS drives a fan only once the fan reads macOS's mode.
    @Test func macOSDrivesOnlyOnceTheFanSaysSo() {
        func status(_ state: Status.State, _ mode: UInt8?) -> Status {
            Status(state: state, fans: [FanStatus(actual: 2000, target: 2000, minimum: 1000, maximum: 4900, mode: mode)])
        }
        #expect(status(.off, 1).handingBack)
        #expect(status(.held, 1).handingBack)
        #expect(!status(.off, 0).handingBack)
        #expect(!status(.controlling, 1).handingBack)
        #expect(!status(.acquiring, 1).handingBack)
        // A controller that doesn't report the mode is taken at its word.
        #expect(!status(.off, nil).handingBack)
        // Nor while the controller hasn't verified the release, whatever the fan last read.
        var unverified = status(.off, 0)
        unverified.unreleased = true
        #expect(unverified.handingBack)
        // Older apps read a status with the mode, and this one reads one without it.
        let decoded = Wire.decode(FanStatus.self, from: Data(#"{"actual":2000,"minimum":1000,"maximum":4900}"#.utf8))
        #expect(decoded?.mode == nil)
    }

    @Test func aFansSpeedIsAPercentOfItsMaximum() {
        let fan = FanStatus(actual: 2450, target: 2450, minimum: 1000, maximum: 4900)
        #expect(fan.percent == 50)
        #expect(fan.rpm(at: 78) == 3822)
        #expect(fan.rpm(at: 5) == 1000)
        #expect(FanStatus(actual: nil, target: nil, minimum: 1000, maximum: 4900).percent == nil)
    }

    @Test func theUpdateButtonFollowsTheUpdater() {
        #expect(UpdatePolicy.action(nil) == .check)
        #expect(UpdatePolicy.action(UpdateStatus(state: .current)) == .check)
        #expect(UpdatePolicy.action(UpdateStatus(state: .failed)) == .check)
        #expect(UpdatePolicy.action(UpdateStatus(state: .available, commit: "b")) == .install)
        #expect(UpdatePolicy.action(UpdateStatus(state: .ready, commit: "b")) == .install)
        #expect(UpdatePolicy.action(UpdateStatus(state: .preparing)) == nil)
    }

    @Test func everyPresetSaysWhatItIsFor() {
        for preset in Preset.allCases { #expect(!preset.summary.isEmpty) }
    }
}
