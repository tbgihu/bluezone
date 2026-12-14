import Foundation

/// What macOS typically runs each fan at on this Mac, by whole degree of the control temperature: the line the window
/// draws for macOS, learned while macOS drives the fans. Only drawn: no command to a fan depends on it.
///
/// macOS's fan follows the load, some 20 s behind it, while the chip's temperature follows within seconds. So a second
/// counts only once the targets have held for `hold` after it: neither the start of a load, with the fan still an idle
/// Mac's, nor its end, with the fan still the load's, says what macOS runs at the degrees the chip passes.
public struct MacOSLine: Codable, Equatable, Sendable {
    /// Raised whenever what the file holds changes: one of another version is no line.
    static let version = 1
    static let degrees = 150
    /// Seconds a target must hold, within 20 rpm, for what was seen before it to count.
    static let hold = 30
    /// No fan's target, rpm: one above it is a reading gone wrong.
    static let highest = 65000.0
    /// Seconds seen at a degree before it is drawn, and how many the average looks back over.
    static let enough = 60.0
    static let memory = 3600.0

    /// The Mac it was learned on: a moved drive or a restored backup starts again.
    public let model: String
    /// Per fan and degree, the seconds counted and the average target, rpm.
    private var seconds: [[Double]]
    private var typical: [[Double]]
    /// The last `hold` seconds, which don't count yet.
    private var recent: [(temperature: Double, targets: [Double])] = []

    public init(model: String, fans: Int) {
        self.model = model
        seconds = Array(repeating: Array(repeating: 0, count: Self.degrees), count: fans)
        typical = seconds
    }

    public static func == (a: Self, b: Self) -> Bool { a.model == b.model && a.seconds == b.seconds && a.typical == b.typical }

    /// One second of macOS running the fans at `targets`.
    mutating func observe(_ targets: [Double], at temperature: Double) {
        guard targets.allSatisfy({ !$0.isNaN }) else { return interrupt() }
        let seen = targets.map { min(max($0, 0), Self.highest) }
        if let first = recent.first, zip(first.targets, seen).contains(where: { abs($0 - $1) > 20 }) { recent = [] }
        recent.append((temperature, seen))
        guard recent.count > Self.hold else { return }
        let (temperature, targets) = recent.removeFirst()
        let degree = Int(min(max(temperature, 0), Double(Self.degrees - 1)))
        for (fan, target) in targets.enumerated() {
            seconds[fan][degree] = min(seconds[fan][degree] + 1, Self.memory)
            typical[fan][degree] += (target - typical[fan][degree]) / seconds[fan][degree]
        }
    }

    /// Something else than macOS has the fans, or a reading is missing: what was just seen doesn't count.
    mutating func interrupt() { recent = [] }

    /// Each fan's line, trimmed to the degrees seen.
    var measured: [Measured] {
        zip(seconds, typical).map { seconds, typical in
            let seen = seconds.indices.filter { seconds[$0] >= Self.enough }
            guard let first = seen.first, let last = seen.last else { return Measured(from: 0, typical: []) }
            return Measured(from: first, typical: (first...last).map { seconds[$0] >= Self.enough ? Int(typical[$0].rounded()) : nil })
        }
    }

    private enum CodingKeys: String, CodingKey { case version, model, seconds, typical }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "another version")
        }
        func rows(_ key: CodingKeys, _ range: ClosedRange<Double>) throws -> [[Double]] {
            let rows = try container.decode([[Double]].self, forKey: key)
            guard rows.allSatisfy({ $0.count == Self.degrees }) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "a row isn't \(Self.degrees) degrees")
            }
            return rows.map { $0.map { min(max($0, range.lowerBound), range.upperBound) } }
        }
        model = try container.decode(String.self, forKey: .model)
        seconds = try rows(.seconds, 0...Self.memory)
        typical = try rows(.typical, 0...Self.highest)
        guard seconds.count == typical.count else {
            throw DecodingError.dataCorruptedError(forKey: .typical, in: container, debugDescription: "a fan's row is missing")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(model, forKey: .model)
        try container.encode(seconds, forKey: .seconds)
        try container.encode(typical, forKey: .typical)
    }

    /// Whether it is this Mac's, with a row for each fan.
    func fits(model: String, fans: Int) -> Bool { self.model == model && seconds.count == fans }
}
