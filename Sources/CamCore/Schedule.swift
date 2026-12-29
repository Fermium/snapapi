import Foundation

/// Runs a job at the times `next` gives. Times missed while the Mac slept are skipped, not made up.
public struct Schedule: Sendable {
    /// Later than this, a run counts as missed.
    static let grace: TimeInterval = 30

    public static func timer(every seconds: TimeInterval, from start: Date = Date()) -> @Sendable (Date) -> Date? {
        { now in
            guard seconds > 0 else { return nil }
            let passed = (now.timeIntervalSince(start) / seconds).rounded(.down)
            return start.addingTimeInterval((max(0, passed) + 1) * seconds)
        }
    }

    public static func run(next: @escaping @Sendable (Date) -> Date?, job: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task {
            var last = Date()
            while !Task.isCancelled, let due = next(max(last, Date())) {
                // Short sleeps, so a changed clock or time zone is noticed.
                while !Task.isCancelled, due.timeIntervalSinceNow > 0 {
                    try? await Task.sleep(for: .seconds(min(due.timeIntervalSinceNow, 20)))
                }
                if Task.isCancelled { return }
                last = due
                if Date().timeIntervalSince(due) <= grace { await job() }
            }
        }
    }
}
