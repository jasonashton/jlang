import Foundation

public enum StudyPeriod: String, CaseIterable, Sendable {
    case day = "Day"
    case week = "Week"
    case year = "Year"
    case allTime = "All Time"

    public var calendarComponent: Calendar.Component? {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .year: .year
        case .allTime: nil
        }
    }
}

public struct StudyTotals: Sendable, Equatable {
    public internal(set) var wordsRead = 0
    public internal(set) var sentencesRead = 0
    public internal(set) var wordsAdded = 0
    public internal(set) var wordsLearned = 0
    public internal(set) var newKnownWords = 0

    var isActive: Bool { wordsRead > 0 || wordsAdded > 0 || wordsLearned > 0 || newKnownWords > 0 }

    mutating func add(_ other: Self) {
        wordsRead += other.wordsRead
        sentencesRead += other.sentencesRead
        wordsAdded += other.wordsAdded
        wordsLearned += other.wordsLearned
        newKnownWords += other.newKnownWords
    }
}

public struct StudyStatistics: Sendable {
    public struct Day: Identifiable, Sendable {
        public let date: Date
        public let totals: StudyTotals
        public var id: Date { date }
        public var isActive: Bool { totals.isActive }
    }

    public let days: [Day]
    public let totals: StudyTotals
    public let activeDays: Int
    public let currentStreak: Int
    public let longestStreak: Int
    public let knownWords: Int
    public let learningWords: Int

    init(
        daily: [Int: StudyTotals], knownWords: Int, learningWords: Int,
        period: StudyPeriod, containing date: Date, today: Date, calendar: Calendar
    ) {
        self.knownWords = knownWords
        self.learningWords = learningWords
        let interval = period.calendarComponent.flatMap { calendar.dateInterval(of: $0, for: date) }
        let today = calendar.startOfDay(for: today)
        var streak = 0
        var best = 0
        var previous: Date?
        var total = StudyTotals()
        var activeDays = 0
        var days: [Day] = []
        for (key, activity) in daily.sorted(by: { $0.key < $1.key }) {
            guard let day = calendar.date(forStudyDay: key), day <= today else { continue }
            if activity.isActive {
                let yesterday = calendar.date(byAdding: .day, value: -1, to: day)
                streak = previous == yesterday ? streak + 1 : 1
                best = max(best, streak)
                previous = day
            }
            if let interval, !(day >= interval.start && day < interval.end) { continue }
            total.add(activity)
            if activity.isActive { activeDays += 1 }
            days.append(Day(date: day, totals: activity))
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        currentStreak = previous == today || previous == yesterday ? streak : 0
        longestStreak = best
        self.days = days
        totals = total
        self.activeDays = activeDays
    }
}

extension Calendar {
    private var gregorianDays: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    func studyDay(for date: Date) -> Int {
        let parts = gregorianDays.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    func date(forStudyDay day: Int) -> Date? {
        guard day > 0 else { return nil }
        return gregorianDays.date(from: DateComponents(year: day / 10_000, month: day / 100 % 100, day: day % 100))
            .map { startOfDay(for: $0) }
    }
}
