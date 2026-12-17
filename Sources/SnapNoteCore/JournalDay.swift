import Foundation

/// Dates in the journal are local calendar days, independent of display locale.
public enum JournalDay {
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        return calendar
    }

    public static var today: String { key(Date()) }

    public static func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    public static func date(_ key: String) -> Date? {
        guard JournalMarkdown.isValidDay(key) else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    public static func adding(_ days: Int, to key: String) -> String {
        guard let start = date(key), let value = calendar.date(byAdding: .day, value: days, to: start)
        else { return key }
        return Self.key(value)
    }
}
