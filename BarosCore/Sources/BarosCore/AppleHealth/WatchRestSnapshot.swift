import Foundation

/// Only the dates needed to draw the dial. A missing interval explicitly clears an earlier rest.
public struct WatchRestSnapshot: Codable, Equatable, Sendable {
    public let workoutID: UUID
    public let interval: DateInterval?

    public init(workoutID: UUID, interval: DateInterval?) {
        self.workoutID = workoutID
        self.interval = interval
    }

    public init(workoutID: UUID, period: RestTimerPeriod?) {
        self.workoutID = workoutID
        if let period, !period.isFinished, !period.rest.wasSkipped, period.rest.sessionID == workoutID,
           period.rest.endsAt > period.rest.startedAt {
            interval = DateInterval(start: period.rest.startedAt, end: period.rest.endsAt)
        } else {
            interval = nil
        }
    }

    public func countdown(at date: Date) -> (seconds: Int, fraction: Double)? {
        guard let interval, interval.duration > 0 else { return nil }
        let remaining = interval.end.timeIntervalSince(date)
        guard remaining > 0, let seconds = Int(exactly: remaining.rounded(.up)) else { return nil }
        return (seconds, min(1, remaining / interval.duration))
    }
}
