import Foundation

public enum StudyGoal: Int, CaseIterable, Codable, Sendable {
    case two = 2
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30
    case sixty = 60

    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

public struct DailyStudyProgress: Equatable, Sendable {
    public let goal: StudyGoal
    public let activeSeconds: TimeInterval

    public init(goal: StudyGoal = .five, activeSeconds: TimeInterval = 0) {
        self.goal = goal
        self.activeSeconds = activeSeconds
    }
}

public struct StudyClock {
    private struct Sample {
        let date: Date
        let uptime: TimeInterval
    }

    private var anchor: Sample?
    private var idleLimit: TimeInterval?

    public init() {}

    public mutating func begin(idleLimit: TimeInterval?, date: Date, uptime: TimeInterval) {
        self.idleLimit = idleLimit
        anchor = idleLimit.map { _ in Sample(date: date, uptime: uptime) }
    }

    public mutating func interact(date: Date, uptime: TimeInterval) -> DateInterval? {
        guard let idleLimit, let start = anchor else { return nil }
        anchor = Sample(date: date, uptime: uptime)
        let elapsed = uptime - start.uptime
        // Use monotonic elapsed time, and discard spans that cross a wall-clock adjustment.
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
