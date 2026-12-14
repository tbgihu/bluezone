import Foundation

/// One line of the chart and its key in the legend: macOS's own (Off), a preset's, or the Custom curve.
struct Series: Equatable {
    let preset: Preset
    let title: String
    /// Its corners, coolest first: straight between them, and nothing drawn beyond them.
    let points: [CurvePoint]
    /// The line of the chosen preset: solid and filled. The others are thin, each in its own colour and dashes.
    let chosen: Bool

    /// What the chart draws for `preset`, in the legend's order: both presets, macOS's line once it is known, and
    /// the Custom curve. `curve` is the chosen one as shown, an edit under way included; `custom` the one saved.
    /// A curve is drawn once: a saved Custom curve equal to a preset's isn't listed beside it, and a chosen one
    /// takes the preset's place and says so.
    static func all(_ preset: Preset, curve: Curve?, custom: Curve?, macOS: [CurvePoint],
                    over temperatures: ClosedRange<Double>) -> [Series] {
        let own = preset == .custom ? curve : custom
        let twin = [Preset.sustained, .everyday].first { $0.curve == own }
        var all: [Series] = []
        for built in [Preset.sustained, .everyday] where !(preset == .custom && built == twin) {
            all.append(Series(preset: built, title: built.title, points: built.curve!.line(over: temperatures), chosen: built == preset))
        }
        if macOS.count > 1 { all.append(Series(preset: .off, title: "macOS", points: macOS, chosen: preset == .off)) }
        if let own, preset == .custom || twin == nil {
            let title = twin.map { "\(Preset.custom.title), same as \($0.title)" } ?? Preset.custom.title
            all.append(Series(preset: .custom, title: title, points: own.line(over: temperatures), chosen: preset == .custom))
        }
        return all
    }

    /// The percent at `temperature`; `nil` beyond the ends.
    func percent(at temperature: Double) -> Double? {
        guard let first = points.first, let last = points.last, (first.temperature...last.temperature).contains(temperature) else { return nil }
        return Curve(points).percent(at: temperature)
    }
}

extension Curve {
    /// The corners of the curve as it is enforced, over `temperatures`: level from the coolest to its first and from
    /// its last on.
    func line(over temperatures: ClosedRange<Double>) -> [CurvePoint] {
        var line = enforced.points
        guard let first = line.first, let last = line.last else { return [] }
        if first.temperature > temperatures.lowerBound { line.insert(CurvePoint(temperatures.lowerBound, first.percent), at: 0) }
        if last.temperature < temperatures.upperBound { line.append(CurvePoint(temperatures.upperBound, last.percent)) }
        return line
    }
}

/// A stretch of the plot that one or more thin lines run along together. Where they coincide (the presets share
/// their lowest speed, and full speed) they take turns, a dash each, so none hides another.
struct Stretch: Equatable {
    /// The lines in it, as indices into those given.
    let lines: [Int]
    var points: [CurvePoint]

    /// Lines this close, in percent, are one to the eye.
    static let closeness = 0.3

    static func split(_ series: [Series]) -> [Stretch] {
        let corners = Set(series.flatMap { $0.points.map(\.temperature) }).sorted()
        var done: [Stretch] = [], open: [Stretch] = []
        for (from, to) in zip(corners, corners.dropFirst()) {
            var groups: [Stretch] = []
            for (index, one) in series.enumerated() {
                guard let start = one.percent(at: from), let end = one.percent(at: to) else { continue }
                if let group = groups.firstIndex(where: { abs($0.points[0].percent - start) < closeness && abs($0.points[1].percent - end) < closeness }) {
                    groups[group] = Stretch(lines: groups[group].lines + [index], points: groups[group].points)
                } else {
                    groups.append(Stretch(lines: [index], points: [CurvePoint(from, start), CurvePoint(to, end)]))
                }
            }
            // A stretch goes on while the same lines share it.
            done += open.filter { old in !groups.contains { $0.lines == old.lines } }
            open = groups.map { group in
                guard let before = open.first(where: { $0.lines == group.lines }) else { return group }
                return Stretch(lines: group.lines, points: before.points + [group.points[1]])
            }
        }
        return done + open
    }
}
