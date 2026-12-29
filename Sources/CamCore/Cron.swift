import Foundation

/// A five field cron expression: minute, hour, day of month, month, day of week.
public struct Cron: Hashable, Sendable {
    public enum ParseError: Error, Equatable {
        case fieldCount(Int)
        case badField(String)
        case neverRuns

        public var message: String {
            switch self {
            case .fieldCount: "Five fields: minute, hour, day, month, weekday"
            case .badField(let field): "Can't read \(field)"
            case .neverRuns: "This never runs"
            }
        }
    }

    public let expression: String
    let minutes: [Int]
    let hours: [Int]
    let days: Set<Int>
    let months: Set<Int>
    let weekdays: Set<Int>
    let anyHour: Bool
    let anyDay: Bool
    let anyWeekday: Bool

    private static let shortcuts = [
        "@hourly": "0 * * * *", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@weekly": "0 0 * * 0",
        "@monthly": "0 0 1 * *", "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *",
    ]
    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    public init(_ text: String) throws(ParseError) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fields = (Self.shortcuts[trimmed] ?? trimmed).split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { throw .fieldCount(fields.count) }
        expression = trimmed
        minutes = try Self.values(fields[0], 0...59).sorted()
        hours = try Self.values(fields[1], 0...23).sorted()
        days = try Self.values(fields[2], 1...31)
        months = try Self.values(fields[3], 1...12, names: Self.monthNames, firstName: 1)
        weekdays = Set(try Self.values(fields[4], 0...7, names: Self.dayNames, firstName: 0).map { $0 % 7 })
        anyHour = fields[1].hasPrefix("*")
        anyDay = fields[2].hasPrefix("*")
        anyWeekday = fields[4].hasPrefix("*")
        let longest = [1: 31, 2: 29, 3: 31, 4: 30, 5: 31, 6: 30, 7: 31, 8: 31, 9: 30, 10: 31, 11: 30, 12: 31]
        if anyWeekday, !months.contains(where: { month in days.contains { $0 <= longest[month]! } }) { throw .neverRuns }
    }

    private static func values(_ field: String, _ range: ClosedRange<Int>, names: [String] = [], firstName: Int = 0) throws(ParseError) -> Set<Int> {
        func number(_ s: Substring) -> Int? {
            if let i = names.firstIndex(of: String(s)) { return i + firstName }
            guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(s)
        }
        var out = Set<Int>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let pieces = part.split(separator: "/", omittingEmptySubsequences: false)
            guard let base = pieces.first, pieces.count <= 2 else { throw .badField(field) }
            var step = 1
            if pieces.count == 2 {
                guard let s = number(pieces[1]), s > 0 else { throw .badField(field) }
                step = s
            }
            let low: Int, high: Int
            if base == "*" {
                (low, high) = (range.lowerBound, range.upperBound)
            } else {
                let ends = base.split(separator: "-", omittingEmptySubsequences: false)
                guard ends.count <= 2, let first = ends.first, let a = number(first) else { throw .badField(field) }
                if ends.count == 2 {
                    guard let b = number(ends[1]) else { throw .badField(field) }
                    (low, high) = (a, b)
                } else {
                    (low, high) = (a, pieces.count == 2 ? range.upperBound : a)
                }
            }
            guard range.contains(low), range.contains(high), low <= high else { throw .badField(field) }
            out.formUnion(stride(from: low, through: high, by: step))
        }
        return out
    }

    /// Cron's own rule: when both day fields are restricted, either one matching is enough.
    private func matches(day: Int, month: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        let d = days.contains(day), w = weekdays.contains(weekday)
        if anyDay || anyWeekday { return d && w }
        return d || w
    }

    /// The next run after `date`. A time skipped by daylight saving runs when the clock has moved on;
    /// a time that happens twice runs once, unless the hour is a wildcard.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        var day = calendar.startOfDay(for: date)
        for _ in 0..<(366 * 9) {
            let c = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            if matches(day: c.day!, month: c.month!, weekday: c.weekday! - 1), let hit = first(after: date, on: c, calendar: calendar) { return hit }
            guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = calendar.startOfDay(for: following)
        }
        return nil
    }

    private func first(after date: Date, on day: DateComponents, calendar: Calendar) -> Date? {
        var best: Date?
        func offer(_ d: Date) { if d > date, best.map({ d < $0 }) ?? true { best = d } }
        for hour in hours {
            for minute in minutes {
                var c = DateComponents(year: day.year, month: day.month, day: day.day)
                c.hour = hour
                c.minute = minute
                guard let d = calendar.date(from: c) else { continue }
                offer(d)
                if anyHour {
                    let again = d.addingTimeInterval(3600)
                    let r = calendar.dateComponents([.hour, .minute], from: again)
                    if r.hour == hour, r.minute == minute { offer(again) }
                }
            }
            // Hours come in order, so the first hour with a hit has the earliest one.
            if best != nil, !anyHour { break }
        }
        return best
    }
}
