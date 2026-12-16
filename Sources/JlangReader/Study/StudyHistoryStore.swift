import Foundation

struct ReadingActivity: Codable, Sendable {
    var words = 0
    var sentences = 0
    var pace: ReadingPace?
}

/// Owns reading activity, encountered word counts, active study goals/time, and statistics.
///
/// Activity data lives in `study-activity.json` (migrated automatically from legacy `library.json`
/// files on first access) so high-frequency reading position updates stay small.
struct StudyHistoryStore {
    struct ActivityData: Codable, Sendable {
        var encounteredForms: Set<String>?
        var wordEncounters: [String: Int]?
        var readingActivity: [Int: ReadingActivity]?
        var lingQStreak: LingQStreak?
    }

    private let calendar: Calendar
    private var activeStudyFile: JSONFileStore<ActiveStudyHistory>
    private var activityFile: JSONFileStore<ActivityData>

    init(directory: URL, calendar: Calendar) {
        self.calendar = calendar
        self.activeStudyFile = JSONFileStore(url: directory.appendingPathComponent("active-study.json"))
        self.activityFile = JSONFileStore(url: directory.appendingPathComponent("study-activity.json"))
    }

    /// Migrates legacy reading activity and encounter fields out of `library.json` once.
    mutating func migrateLegacyActivityIfNeeded(from catalogStore: inout BookCatalogStore) throws {
        var catalog = try catalogStore.loadCatalog()
        guard catalog.hasLegacyActivity else { return }
        if try activityFile.loadOptional() == nil {
            let migrated = ActivityData(
                encounteredForms: catalog.encounteredForms,
                wordEncounters: catalog.wordEncounters,
                readingActivity: catalog.readingActivity,
                lingQStreak: catalog.lingQStreak
            )
            try activityFile.save(migrated)
        }
        catalog.clearLegacyActivity()
        try catalogStore.saveCatalog(catalog)
    }

    mutating func loadActivity() throws -> ActivityData {
        try activityFile.load(default: ActivityData.init)
    }

    mutating func wordEncounters() throws -> [String: Int] {
        try loadActivity().wordEncounters ?? [:]
    }

    mutating func recordReading(
        _ passage: ArraySlice<String>, readingSeconds: TimeInterval?, on date: Date
    ) throws {
        let day = try studyDay(for: date)
        var data = try loadActivity()
        var encounters = data.wordEncounters ?? [:]
        var words = 0
        for text in passage {
            words += WordForms.count(in: text, into: &encounters)
        }
        var reading = data.readingActivity ?? [:]
        var entry = reading[day, default: ReadingActivity()]
        entry.words += words
        entry.sentences += passage.count
        if words > 0, let readingSeconds, (1...300).contains(readingSeconds) {
            var pace = entry.pace ?? ReadingPace()
            pace.add(ReadingPace(words: words, seconds: readingSeconds))
            entry.pace = pace
        }
        reading[day] = entry
        data.wordEncounters = encounters
        data.readingActivity = reading
        try activityFile.save(data)
    }

    mutating func transferLingQStreak(days: Int, lastGoalWasToday: Bool, on date: Date) throws {
        guard LingQImport.validStreak(days),
              let anchor = calendar.date(byAdding: .day, value: lastGoalWasToday ? 0 : -1, to: date) else {
            throw LingQImport.ImportError.invalidStreak
        }
        var data = try loadActivity()
        data.lingQStreak = LingQStreak(days: days, lastStudyDay: calendar.studyDay(for: anchor))
        try activityFile.save(data)
    }

    mutating func enableActiveStudy(
        on date: Date, cards: [String: StoredWordCard]
    ) throws -> StudyGoal {
        if let history = try activeStudyFile.loadOptional() { return history.goal }
        let today = calendar.studyDay(for: date)
        let activity = try loadActivity()
        let hadReading = (activity.readingActivity?[today]?.words ?? 0) > 0
        let hadVocabulary = cards.contains { spelling, record in
            let milestones = record.milestones
            return !spelling.contains(" ") && (milestones.added == today || milestones.learned == today || milestones.known == today)
        }
        let history = ActiveStudyHistory(firstDay: today, firstDayWasAlreadyEarned: hadReading || hadVocabulary)
        try activeStudyFile.save(history)
        return history.goal
    }

    mutating func setStudyGoal(_ goal: StudyGoal, on date: Date) throws {
        guard var history = try activeStudyFile.loadOptional() else { return }
        let studyDate = history.dayEnd.studyDate(containing: date, calendar: calendar)
        history.setGoal(goal, today: calendar.studyDay(for: studyDate))
        try activeStudyFile.save(history)
    }

    mutating func studyDayEnd() throws -> StudyDayEnd {
        try activeStudyFile.loadOptional()?.dayEnd ?? .midnight
    }

    mutating func setStudyDayEnd(_ dayEnd: StudyDayEnd, on date: Date, cards: [String: StoredWordCard]) throws {
        _ = try enableActiveStudy(on: date, cards: cards)
        guard var history = try activeStudyFile.loadOptional() else { return }
        history.dayEndMinutes = dayEnd.minutesAfterMidnight
        try activeStudyFile.save(history)
    }

    mutating func studyDay(for date: Date) throws -> Int {
        try calendar.studyDay(for: studyDayEnd().studyDate(containing: date, calendar: calendar))
    }

    mutating func todayStudyProgress(on date: Date) throws -> DailyStudyProgress {
        let history = try activeStudyFile.loadOptional()
        let studyDate = (history?.dayEnd ?? .midnight).studyDate(containing: date, calendar: calendar)
        return DailyStudyProgress(goal: history?.goal ?? .five,
                                  activeSeconds: history?.days[calendar.studyDay(for: studyDate)]?.seconds ?? 0)
    }

    mutating func recordActiveStudy(_ interval: DateInterval, today: Date) throws -> DailyStudyProgress {
        guard interval.duration > 0, interval.duration <= 300,
              var history = try activeStudyFile.loadOptional() else { return try todayStudyProgress(on: today) }
        var start = interval.start
        while start < interval.end, let boundary = history.dayEnd.nextBoundary(after: start, calendar: calendar),
              boundary > start {
            let end = min(boundary, interval.end)
            let studyDate = history.dayEnd.studyDate(containing: start, calendar: calendar)
            history.add(seconds: end.timeIntervalSince(start), on: calendar.studyDay(for: studyDate))
            start = end
        }
        try activeStudyFile.save(history)
        return try todayStudyProgress(on: today)
    }

    mutating func readingPace(on date: Date) throws -> ReadingPace {
        let endOfStudyDay = try studyDayEnd()
        let today = endOfStudyDay.studyDate(containing: date, calendar: calendar)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let recentDays = calendar.studyDay(for: start)...calendar.studyDay(for: today)
        var recent = ReadingPace()
        var history = ReadingPace()
        for (day, activity) in try loadActivity().readingActivity ?? [:] {
            guard day <= recentDays.upperBound, let pace = activity.pace else { continue }
            history.add(pace)
            if recentDays.contains(day) { recent.add(pace) }
        }
        return recent.seconds >= ReadingTimeEstimate.minimumPaceSeconds ? recent : history
    }

    mutating func statistics(
        for period: StudyPeriod, containing date: Date, today: Date, cards: [String: StoredWordCard]
    ) throws -> StudyStatistics {
        let activity = try loadActivity()
        let activeStudy = try activeStudyFile.loadOptional()
        let reading = activity.readingActivity ?? [:]
        var daily = reading.mapValues {
            StudyTotals(wordsRead: $0.words, sentencesRead: $0.sentences, readingPace: $0.pace ?? ReadingPace())
        }
        for (day, activeDay) in activeStudy?.days ?? [:] {
            daily[day, default: StudyTotals()].activeSeconds = activeDay.seconds
        }
        var known = 0
        var learning = 0
        for (spelling, record) in cards where !spelling.contains(" ") {
            if record.card.status == .learned { known += 1 }
            if record.card.status == .learning { learning += 1 }
            if let added = record.milestones.added, added > 0 { daily[added, default: StudyTotals()].wordsAdded += 1 }
            if let learned = record.milestones.learned, learned > 0 { daily[learned, default: StudyTotals()].wordsLearned += 1 }
            if let knownDay = record.milestones.known, knownDay > 0 { daily[knownDay, default: StudyTotals()].newKnownWords += 1 }
        }
        let studyDate = (activeStudy?.dayEnd ?? .midnight).studyDate(containing: today, calendar: calendar)
        return StudyStatistics(daily: daily, knownWords: known, learningWords: learning,
                               period: period, containing: date, today: studyDate, calendar: calendar,
                               lingQStreak: activity.lingQStreak, activeStudy: activeStudy)
    }
}
