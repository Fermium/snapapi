import Foundation
import Testing
@testable import CamCore

@Suite struct CronTests {
    private func calendar(_ zone: String = "Europe/Rome") -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func date(_ text: String, _ c: Calendar) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = c
        f.timeZone = c.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: text)!
    }

    @Test(arguments: [
        ("* * * * *", "2026-12-28 10:15:30", "2026-12-28 10:16:00"),
        ("*/15 * * * *", "2026-12-28 10:15:00", "2026-12-28 10:30:00"),
        ("0 9 * * 1-5", "2026-12-25 09:00:00", "2026-12-28 09:00:00"),
        ("0 9 * * mon-fri", "2026-12-26 12:00:00", "2026-12-28 09:00:00"),
        ("30 18 1 jan,jul *", "2026-12-28 10:00:00", "2027-01-01 18:30:00"),
        ("0 0 31 * *", "2027-01-31 00:00:00", "2027-03-31 00:00:00"),
        ("0 12 29 2 *", "2026-12-28 10:00:00", "2028-02-29 12:00:00"),
        ("5-10/2 8,20 * * *", "2026-12-28 08:07:00", "2026-12-28 08:09:00"),
        ("5/20 * * * *", "2026-12-28 08:06:00", "2026-12-28 08:25:00"),
        ("0 6 * * 7", "2026-12-28 10:00:00", "2027-01-03 06:00:00"),
        ("0 6 * * 0", "2026-12-28 10:00:00", "2027-01-03 06:00:00"),
        // Both day fields set: either one is enough.
        ("0 0 13 * 5", "2026-12-28 10:00:00", "2027-01-01 00:00:00"),
        ("@daily", "2026-12-28 10:00:00", "2026-12-29 00:00:00"),
        ("@hourly", "2026-12-31 23:30:00", "2027-01-01 00:00:00"),
    ]) func nextRun(_ expression: String, _ after: String, _ expected: String) throws {
        let c = calendar()
        #expect(try Cron(expression).next(after: date(after, c), calendar: c) == date(expected, c))
    }

    @Test(arguments: ["", "* * * *", "* * * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * * 13 *", "* * * * 8",
                      "a * * * *", "5-1 * * * *", "*/0 * * * *", "1,,2 * * * *", "1- * * * *", "-1 * * * *", "1/2/3 * * * *", "+5 * * * *", "0 0 30 2 *", "@often"])
    func badExpressionsAreRefused(_ expression: String) {
        #expect(throws: Cron.ParseError.self) { try Cron(expression) }
    }

    @Test func errorsNameTheField() {
        #expect(throws: Cron.ParseError.badField("61")) { try Cron("61 * * * *") }
        #expect(throws: Cron.ParseError.fieldCount(3)) { try Cron("1 2 3") }
        #expect(throws: Cron.ParseError.neverRuns) { try Cron("0 0 31 2,4 *") }
    }

    @Test func aTimeSkippedInSpringStillRunsOnce() throws {
        let c = calendar(), cron = try Cron("30 2 * * *")
        // Rome skips 02:00 to 03:00 on 28 March 2027.
        let first = try #require(cron.next(after: date("2027-03-27 12:00:00", c), calendar: c))
        #expect(first == date("2027-03-28 03:30:00", c))
        #expect(cron.next(after: first, calendar: c) == date("2027-03-29 02:30:00", c))
    }

    @Test func aTimeRepeatedInAutumn() throws {
        // Rome repeats 02:00 to 03:00 on 31 October 2027.
        let c = calendar(), start = date("2027-10-31 01:59:00", c)
        var daily: [Date] = [], quarter: [Date] = [], a = start, b = start
        for _ in 0..<2 { a = try #require(try Cron("30 2 * * *").next(after: a, calendar: c)); daily.append(a) }
        #expect(daily[1].timeIntervalSince(daily[0]) == 25 * 3600)
        for _ in 0..<9 { b = try #require(try Cron("*/15 * * * *").next(after: b, calendar: c)); quarter.append(b) }
        #expect(zip(quarter, quarter.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 900 })
    }

    @Test func timerKeepsItsBeatAndSkipsWhatItMissed() {
        let start = Date(timeIntervalSince1970: 1000), next = Schedule.timer(every: 10, from: start)
        #expect(next(start) == start.addingTimeInterval(10))
        #expect(next(start.addingTimeInterval(14)) == start.addingTimeInterval(20))
        #expect(next(start.addingTimeInterval(3605)) == start.addingTimeInterval(3610))
    }

    @Test func scheduleRunsTheJobAndStopsWhenCancelled() async throws {
        let count = Counter()
        let task = Schedule.run(next: Schedule.timer(every: 0.05)) { await count.add() }
        try await until { await count.value >= 3 }
        task.cancel()
        await task.value
        let after = await count.value
        try await Task.sleep(for: .milliseconds(150))
        #expect(await count.value == after)
    }
}

actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
