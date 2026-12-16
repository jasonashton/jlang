import Foundation

struct LingQStreak: Codable {
    let days: Int
    let lastStudyDay: Int
}

/// Calendar granularity for aggregated reading and vocabulary statistics.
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

/// Cumulative timed reading words and seconds used to compute reading speed (WPM).
public struct ReadingPace: Codable, Sendable, Equatable {
    public private(set) var words: Int
    public private(set) var seconds: TimeInterval

    public init(words: Int = 0, seconds: TimeInterval = 0) {
        self.words = words
        self.seconds = seconds
    }

    public var wordsPerMinute: Double? {
        seconds > 0 ? Double(words) * 60 / seconds : nil
    }

    public mutating func add(_ other: Self) {
        words += other.words
        seconds += other.seconds
    }
}

/// Aggregated reading, vocabulary milestone, and active-study counters for a period or day.
public struct StudyTotals: Sendable, Equatable {
    public internal(set) var wordsRead = 0
    public internal(set) var sentencesRead = 0
    public internal(set) var wordsAdded = 0
    public internal(set) var wordsLearned = 0
    public internal(set) var newKnownWords = 0
    public internal(set) var activeSeconds: TimeInterval = 0
    public internal(set) var readingPace = ReadingPace()

    var hasReadingOrVocabulary: Bool { wordsRead > 0 || wordsAdded > 0 || wordsLearned > 0 || newKnownWords > 0 }
    var isActive: Bool { activeSeconds > 0 || hasReadingOrVocabulary }

    mutating func add(_ other: Self) {
        wordsRead += other.wordsRead
        sentencesRead += other.sentencesRead
        wordsAdded += other.wordsAdded
        wordsLearned += other.wordsLearned
        newKnownWords += other.newKnownWords
        activeSeconds += other.activeSeconds
        readingPace.add(other.readingPace)
    }
}

/// Computed study totals, streaks, daily breakdown, and vocabulary counts for a selected period.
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
    public let goal: StudyGoal
    public let todayActiveSeconds: TimeInterval
    public let todayKeepsStreak: Bool

    public var dailyProgress: DailyStudyProgress {
        DailyStudyProgress(goal: goal, activeSeconds: todayActiveSeconds)
    }

    init(
        daily: [Int: StudyTotals], knownWords: Int, learningWords: Int,
        period: StudyPeriod, containing date: Date, today: Date, calendar: Calendar,
        lingQStreak: LingQStreak?, activeStudy: ActiveStudyHistory?
    ) {
        self.knownWords = knownWords
        self.learningWords = learningWords
        let interval = period.calendarComponent.flatMap { calendar.dateInterval(of: $0, for: date) }
        let today = calendar.startOfDay(for: today)
        let todayKey = calendar.studyDay(for: today)
        goal = activeStudy?.goal ?? .five
        todayActiveSeconds = activeStudy?.days[todayKey]?.seconds ?? 0
        var spans: [ClosedRange<Date>] = []
        if let lingQStreak, LingQImport.validStreak(lingQStreak.days),
           let last = calendar.date(forStudyDay: lingQStreak.lastStudyDay), last <= today,
           let first = calendar.date(byAdding: .day, value: 1 - lingQStreak.days, to: last) {
            spans.append(first...last)
        }
        var total = StudyTotals()
        var activeDays = 0
        var days: [Day] = []
        for (key, activity) in daily.sorted(by: { $0.key < $1.key }) {
            guard let day = calendar.date(forStudyDay: key), day <= today else { continue }
            let legacyCredit = activity.hasReadingOrVocabulary && (activeStudy?.preservesCredit(for: key) ?? true)
            if legacyCredit || activeStudy?.days[key]?.goalMet == true { spans.append(day...day) }
            if let interval, !(day >= interval.start && day < interval.end) { continue }
            total.add(activity)
            if activity.isActive { activeDays += 1 }
            days.append(Day(date: day, totals: activity))
        }
        var streaks: [ClosedRange<Date>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = streaks.last,
               let next = calendar.date(byAdding: .day, value: 1, to: last.upperBound), span.lowerBound <= next {
                streaks[streaks.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                streaks.append(span)
            }
        }
        let lengths = streaks.map { 1 + (calendar.dateComponents([.day], from: $0.lowerBound, to: $0.upperBound).day ?? 0) }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        let lastActivity = streaks.last?.upperBound
        todayKeepsStreak = lastActivity == today
        currentStreak = lastActivity == today || lastActivity == yesterday ? (lengths.last ?? 0) : 0
        longestStreak = lengths.max() ?? 0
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
