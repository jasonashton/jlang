import Foundation

/// Target minutes of confirmed active study time per study day to earn streak credit.
public enum StudyGoal: Int, CaseIterable, Codable, Sendable {
    case two = 2
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30
    case sixty = 60

    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

/// Progress toward the learner's daily active study goal.
public struct DailyStudyProgress: Equatable, Sendable {
    public let goal: StudyGoal
    public let activeSeconds: TimeInterval

    public init(goal: StudyGoal = .five, activeSeconds: TimeInterval = 0) {
        self.goal = goal
        self.activeSeconds = activeSeconds
    }
}

/// Local wall-clock cutoff (minutes after midnight) separating consecutive study days.
public struct StudyDayEnd: Equatable, Sendable {
    public static let midnight = StudyDayEnd(minutesAfterMidnight: 0)!
    public let minutesAfterMidnight: Int

    public init?(minutesAfterMidnight: Int) {
        guard (0..<1_440).contains(minutesAfterMidnight) else { return nil }
        self.minutesAfterMidnight = minutesAfterMidnight
    }

    public func studyDate(containing date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        return date < boundary(on: day, calendar: calendar) ? calendar.startOfDay(for: day - 1) : day
    }

    public func nextBoundary(after date: Date, calendar: Calendar) -> Date? {
        let studyDate = studyDate(containing: date, calendar: calendar)
        return calendar.dateInterval(of: .day, for: studyDate).map { boundary(on: $0.end, calendar: calendar) }
    }

    private func boundary(on day: Date, calendar: Calendar) -> Date {
        guard self != .midnight else { return day }
        return calendar.date(bySettingHour: minutesAfterMidnight / 60, minute: minutesAfterMidnight % 60,
                             second: 0, of: day, matchingPolicy: .nextTime, repeatedTimePolicy: .first) ?? day
    }
}

/// Monotonic interaction timer that credits foreground study spans within an idle threshold.
public struct StudyClock {
    public static let reviewIdleLimit: TimeInterval = 60

    private struct Sample {
        let date: Date
        let uptime: TimeInterval
    }

    public private(set) var discardedIdleSeconds: TimeInterval?
    private var anchor: Sample?
    private var idleLimit: TimeInterval?

    public init() {}

    public mutating func begin(idleLimit: TimeInterval?, date: Date, uptime: TimeInterval) {
        self.idleLimit = idleLimit
        anchor = idleLimit.map { _ in Sample(date: date, uptime: uptime) }
    }

    public mutating func interact(date: Date, uptime: TimeInterval) -> DateInterval? {
        discardedIdleSeconds = nil
        guard let idleLimit, let start = anchor else { return nil }
        anchor = Sample(date: date, uptime: uptime)
        let elapsed = uptime - start.uptime
        // Use monotonic elapsed time, and discard spans that cross a wall-clock adjustment.
        if elapsed > idleLimit { discardedIdleSeconds = elapsed }
        guard elapsed > 0, elapsed <= idleLimit,
              abs(date.timeIntervalSince(start.date) - elapsed) < 2 else { return nil }
        return DateInterval(start: date.addingTimeInterval(-elapsed), duration: elapsed)
    }
}

struct ActiveStudyHistory: Codable {
    struct Day: Codable {
        var seconds: TimeInterval = 0
        var goalMet = false
    }

    let firstDay: Int
    let firstDayWasAlreadyEarned: Bool
    var goal: StudyGoal = .five
    var days: [Int: Day] = [:]
    var dayEndMinutes: Int?

    var dayEnd: StudyDayEnd {
        dayEndMinutes.flatMap(StudyDayEnd.init(minutesAfterMidnight:)) ?? .midnight
    }

    func preservesCredit(for day: Int) -> Bool {
        day < firstDay || (day == firstDay && firstDayWasAlreadyEarned)
    }

    mutating func add(seconds: TimeInterval, on day: Int) {
        var activity = days[day, default: Day()]
        activity.seconds += seconds
        activity.goalMet = activity.goalMet || activity.seconds >= goal.seconds
        days[day] = activity
    }

    mutating func setGoal(_ goal: StudyGoal, today: Int) {
        self.goal = goal
        if var activity = days[today], activity.seconds >= goal.seconds {
            activity.goalMet = true
            days[today] = activity
        }
    }
}
