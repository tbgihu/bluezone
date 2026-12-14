import Foundation
@testable import BluezoneCore

/// A simulated SMC with fans like a Mac mini's (1,000 to 4,900 rpm, `F0Md`): macOS sets each fan's target while its
/// mode is 0, the fan follows its target within a second, and writes are recorded. Nothing here touches hardware.
///
/// Faults can be injected, all off by default, with random choices from `random` so a failing case repeats: a mode
/// that applies late (so a later write can land first), writes accepted but ignored, unreadable fan keys, and macOS
/// taking a fan back.
final class FakeSMC: SMCAccess {
    private(set) var values: [SMCKey: (info: SMCKeyInfo, bytes: [UInt8])] = [:]
    private(set) var writes: [(key: SMCKey, bytes: [UInt8])] = []
    /// Writes to these keys fail with this SMC result.
    var refuse: [SMCKey: UInt8] = [:]
    /// macOS's own target while a fan is in mode 0, unless macOS doesn't set any.
    var macOSTarget = 2950.0
    var macOSSets = true
    /// Whether the SMC keeps a target's fraction, or rounds it to whole rpm.
    var fractions = true
    /// Each fan's speed as a fraction of its target (1: it follows; 0: stalled).
    var following = 1.0

    /// Seconds a written mode takes to apply, drawn for each write.
    var modeLag: ClosedRange<Double> = 0...0
    /// The chance a write returns 0 but changes nothing.
    var ignored = 0.0
    /// The chance a read of a fan key returns nothing.
    var unreadable = 0.0
    /// Keys that can never be read.
    var unreadableKeys: Set<SMCKey> = []
    /// The chance each second that macOS puts a fan in mode 1 back to mode 0.
    var flipBack = 0.0
    var random = SplitMix(seed: 0)

    /// Simulated seconds since the start.
    private(set) var clock = 0.0
    private var pending: [(key: SMCKey, bytes: [UInt8], due: Double)] = []

    init(fans: Int = 1, mode: UInt8 = 0, control: Double? = 80) {
        set("FNum", byte: UInt8(fans))
        for index in 0..<fans {
            set(.fan(index, "Mn"), 1000)
            set(.fan(index, "Mx"), 4900)
            set(.fan(index, "Ac"), macOSTarget)
            set(.fan(index, "Tg"), macOSTarget)
            set(.fan(index, "Md"), byte: mode)
        }
        if let control { set("TCMz", control) }
        set("PSTR", 40)
        set("TPDX", 70)
        set("TH0x", 45)
        set("TVA0", 23)
    }

    func set(_ key: SMCKey, _ value: Double) {
        values[key] = (SMCKeyInfo(size: 4, type: SMCKeyInfo.float), SMCValue.bytes(Float(value)))
    }

    func set(_ key: SMCKey, byte value: UInt8) {
        values[key] = (SMCKeyInfo(size: 1, type: SMCKeyInfo.uint8), [value])
    }

    func remove(_ key: SMCKey) { values[key] = nil }

    /// A key's value as stored, with no fault injected.
    func value(_ key: SMCKey) -> Double? { values[key].map { Double(SMCValue.float($0.bytes)) } }
    func stored(_ key: SMCKey) -> UInt8? { values[key]?.bytes.first }

    /// Fan writes so far, as (key, value).
    var fanWrites: [(String, Double)] {
        writes.map { ($0.key.description, $0.bytes.count == 4 ? Double(SMCValue.float($0.bytes)) : Double($0.bytes[0])) }
    }

    /// One second passes.
    func advance() { pass(1) }

    /// `seconds` pass: late modes land when due, and at each whole second macOS sets the targets of fans it drives
    /// (and may take one back), and every fan reaches its target.
    func pass(_ seconds: Double) {
        let end = clock + seconds
        while clock < end {
            let next = min(end, clock.rounded(.down) + 1)
            land(by: next)
            clock = next
            if clock == clock.rounded(.down) { second() }
        }
    }

    private func land(by time: Double) {
        let due = pending.filter { $0.due <= time }.sorted { $0.due < $1.due }
        pending.removeAll { $0.due <= time }
        for write in due { values[write.key]?.bytes = write.bytes }
    }

    private func second() {
        let count = Int(values["FNum"]?.bytes[0] ?? 0)
        for index in 0..<count {
            if stored(.fan(index, "Md")) == 1, flipBack > 0, random.chance(flipBack) { set(.fan(index, "Md"), byte: 0) }
            if stored(.fan(index, "Md")) == 0, macOSSets { set(.fan(index, "Tg"), macOSTarget) }
            set(.fan(index, "Ac"), (value(.fan(index, "Tg")) ?? 0) * following)
        }
    }

    func info(_ key: SMCKey) -> SMCKeyInfo? { values[key]?.info }

    func read(_ key: SMCKey) -> [UInt8]? {
        if unreadableKeys.contains(key) { return nil }
        if unreadable > 0, key.description.hasPrefix("F"), random.chance(unreadable) { return nil }
        return values[key]?.bytes
    }

    func write(_ key: SMCKey, _ bytes: [UInt8]) -> UInt8 {
        precondition(SMC.writable(key), "a write to \(key), which Bluezone must never write")
        writes.append((key, bytes))
        if let result = refuse[key] { return result }
        guard let info = values[key]?.info, info.size == bytes.count else { return 0x84 }
        if ignored > 0, random.chance(ignored) { return 0 }
        let lag = key.description.hasSuffix("Md") ? random.uniform(modeLag) : 0
        if lag > 0 {
            pending.append((key, bytes, clock + lag))
        } else {
            values[key]!.bytes = fractions || bytes.count != 4 ? bytes : SMCValue.bytes(SMCValue.float(bytes).rounded())
        }
        return 0
    }

    func keyCount() -> Int { values.count }
    func key(at index: Int) -> SMCKey? {
        let sorted = values.keys.sorted { $0.code < $1.code }
        return index < sorted.count ? sorted[index] : nil
    }
}

/// A small seeded generator (SplitMix64), so a random test case repeats.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func uniform(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }
    mutating func pick(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}
