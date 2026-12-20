import Foundation

/// sniffler's files in `history/`: minute records by month (`minutes-YYYY-MM.bin`, kept 13 months), daily
/// aggregates (`days.bin`, kept for good) and its state (`sniffler.json`). A damaged or partial record is skipped,
/// never fatal.
public struct HistoryStore: Sendable {
    public let folder: URL
    /// Minute files kept, the current month included.
    public static let months = 13

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func month(ofMinute minute: UInt32) -> (year: Int, month: Int) {
        let components = Calendar.utc.dateComponents([.year, .month], from: Date(timeIntervalSince1970: TimeInterval(minute) * 60))
        return (components.year!, components.month!)
    }

    private func file(year: Int, month: Int) -> URL {
        folder.appending(path: String(format: "minutes-%04d-%02d.bin", year, month))
    }

    private var days: URL { folder.appending(path: "days.bin") }
    private var state: URL { folder.appending(path: "sniffler.json") }

    public func append(_ record: MinuteRecord) throws {
        let (year, month) = Self.month(ofMinute: record.minute)
        try append(record.bytes, to: file(year: year, month: month))
    }

    public func append(_ records: [DayRecord]) throws {
        guard !records.isEmpty else { return }
        try append(records.flatMap(\.bytes), to: days)
    }

    /// The minute records from `first` to `last` (minutes since 1970), read in chunks.
    public func minutes(from first: UInt32, through last: UInt32) -> [MinuteRecord] {
        var months: [(Int, Int)] = []
        var cursor = Self.month(ofMinute: first)
        let end = Self.month(ofMinute: last)
        while (cursor.year, cursor.month) <= (end.year, end.month) {
            months.append(cursor)
            cursor = cursor.month == 12 ? (cursor.year + 1, 1) : (cursor.year, cursor.month + 1)
        }
        var found: [MinuteRecord] = []
        for (year, month) in months {
            guard let handle = try? FileHandle(forReadingFrom: file(year: year, month: month)) else { continue }
            defer { try? handle.close() }
            while let chunk = try? handle.read(upToCount: MinuteRecord.size * 2048), !chunk.isEmpty {
                let bytes = [UInt8](chunk)
                for offset in stride(from: 0, to: bytes.count - MinuteRecord.size + 1, by: MinuteRecord.size) {
                    if let record = MinuteRecord(bytes[offset..<offset + MinuteRecord.size]),
                       (first...last).contains(record.minute) {
                        found.append(record)
                    }
                }
            }
        }
        return found
    }

    public func dayRecords() -> [DayRecord] {
        guard let data = try? Data(contentsOf: days) else { return [] }
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - DayRecord.size + 1, by: DayRecord.size).compactMap {
            DayRecord(bytes[$0..<$0 + DayRecord.size])
        }
    }

    public func loadState() -> SnifflerState {
        (try? Data(contentsOf: state)).flatMap { Wire.decode(SnifflerState.self, from: $0) } ?? SnifflerState()
    }

    public func save(_ sniffler: SnifflerState) throws {
        try Wire.encode(sniffler).write(to: state, options: .atomic)
    }

    /// Deletes minute files older than `months` months before `now`.
    public func prune(now: Date) {
        let current = Calendar.utc.dateComponents([.year, .month], from: now)
        let oldest = current.year! * 12 + current.month! - Self.months
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("minutes-") && name.hasSuffix(".bin") {
            let parts = name.dropFirst(8).dropLast(4).split(separator: "-").compactMap { Int($0) }
            if parts.count == 2, parts[0] * 12 + parts[1] <= oldest {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    /// Appends whole records only: a file whose length isn't a whole number of records (a write cut short) is cut
    /// back to the last whole one first.
    private func append(_ bytes: [UInt8], to url: URL) throws {
        let size = url.lastPathComponent == "days.bin" ? DayRecord.size : MinuteRecord.size
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end % UInt64(size) != 0 {
            try handle.truncate(atOffset: end - end % UInt64(size))
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: bytes)
    }
}

extension Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}
