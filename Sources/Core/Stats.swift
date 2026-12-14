import Foundation

/// The robust statistics sniffler's detectors use.
public enum Stats {
    public static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return .nan }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// The median absolute deviation scaled to a normal distribution's standard deviation (1.4826 x MAD).
    public static func spread(_ values: [Double]) -> Double {
        let centre = median(values)
        return 1.4826 * median(values.map { abs($0 - centre) })
    }

    /// The one-sided p-value of the Mann-Whitney U test that `x` tends to be larger than `y`, by the normal
    /// approximation with tie and continuity corrections (good from about 8 values a side).
    public static func mannWhitney(_ x: [Double], greaterThan y: [Double]) -> Double {
        let n1 = Double(x.count), n2 = Double(y.count)
        guard n1 > 0, n2 > 0 else { return 1 }
        // Ranks over both samples, ties sharing their mean rank.
        let all = (x.map { ($0, true) } + y.map { ($0, false) }).sorted { $0.0 < $1.0 }
        var rankSumX = 0.0, tieTerm = 0.0, index = 0
        while index < all.count {
            var end = index
            while end + 1 < all.count && all[end + 1].0 == all[index].0 { end += 1 }
            let rank = Double(index + end + 2) / 2
            let tied = Double(end - index + 1)
            tieTerm += tied * tied * tied - tied
            for member in all[index...end] where member.1 { rankSumX += rank }
            index = end + 1
        }
        let u = rankSumX - n1 * (n1 + 1) / 2
        let n = n1 + n2
        let variance = n1 * n2 / 12 * ((n + 1) - tieTerm / (n * (n - 1)))
        guard variance > 0 else { return 1 }
        let z = (u - n1 * n2 / 2 - 0.5) / variance.squareRoot()
        return 0.5 * erfc(z / 2.0.squareRoot())
    }
}
