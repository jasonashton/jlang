import Foundation
import JlangReader

@Observable
@MainActor
final class StudyModel {
    private let store: LibraryStore
    @ObservationIgnored var onError: ((String) -> Void)?

    private(set) var studyProgress = DailyStudyProgress()
    private(set) var readingPace = ReadingPace()
    private(set) var currentStreak: Int?
    private(set) var studyDayEnd = StudyDayEnd.midnight
    private(set) var latestStudyDate = Calendar.autoupdatingCurrent.startOfDay(for: .now)

    var studyGoal: StudyGoal { studyProgress.goal }

    @ObservationIgnored private var studyClock = StudyClock()
    @ObservationIgnored private var readingClock = StudyClock()
    @ObservationIgnored private var readingIdleLimit: TimeInterval?

    private let telemetry: LearningTelemetry

    init(store: LibraryStore, telemetry: LearningTelemetry) {
        self.telemetry = telemetry
        self.store = store
    }

    func start() async throws {
        _ = try await store.enableActiveStudy()
        studyDayEnd = try await store.studyDayEnd()
        readingPace = try await store.readingPace()
    }

    func refreshReadingPace() async throws {
        readingPace = try await store.readingPace()
    }

    func setStudyGoal(_ goal: StudyGoal, isLibrary: Bool) async {
        do {
            try await store.setStudyGoal(goal)
            await refreshDisplay(isLibrary: isLibrary)
        } catch {
            onError?(error.localizedDescription)
        }
    }

    func setStudyDayEnd(_ dayEnd: StudyDayEnd) async {
        do {
            try await store.setStudyDayEnd(dayEnd)
            studyDayEnd = dayEnd
        } catch {
            onError?(error.localizedDescription)
        }
    }

    func refreshDisplay(isLibrary: Bool) async {
        let now = Date.now
        latestStudyDate = studyDayEnd.studyDate(containing: now, calendar: .autoupdatingCurrent)
        do {
            if isLibrary {
                let stats = try await store.statistics(for: .day, containing: latestStudyDate, today: now)
                guard !Task.isCancelled else { return }
                currentStreak = stats.currentStreak
                studyProgress = stats.dailyProgress
            } else {
                let progress = try await store.todayStudyProgress(on: now)
                if !Task.isCancelled { studyProgress = progress }
            }
        } catch {
            if !Task.isCancelled { onError?(error.localizedDescription) }
        }
    }

    func beginStudy(idleLimit: TimeInterval?) {
        studyClock.begin(idleLimit: idleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    func beginReadingMeasurement(idleLimit: TimeInterval?) {
        readingIdleLimit = idleLimit
        readingClock.begin(idleLimit: idleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    func restartReadingMeasurement() {
        beginReadingMeasurement(idleLimit: readingIdleLimit)
    }

    func completedReadingTime(isAudioPlaying: Bool) -> TimeInterval? {
        guard !isAudioPlaying else { return nil }
        return readingClock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime)?.duration
    }

    func studyInteraction(isLibrary: Bool) {
        guard let interval = studyClock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime) else {
            if let seconds = studyClock.discardedIdleSeconds { telemetry.log(.idle(seconds: seconds)) }
            return
        }
        recordStudy(interval, isLibrary: isLibrary)
    }

    func recordStudy(_ interval: DateInterval, isLibrary: Bool) {
        telemetry.log(.study(seconds: interval.duration))
        Task {
            do {
                let progress = try await store.recordActiveStudy(interval)
                let reachedGoal = studyProgress.activeSeconds < progress.goal.seconds
                    && progress.activeSeconds >= progress.goal.seconds
                studyProgress = progress
                if reachedGoal, isLibrary { await refreshDisplay(isLibrary: true) }
            } catch {
                onError?(error.localizedDescription)
            }
        }
    }

    func transferLingQStreak(days: Int, lastGoalWasToday: Bool, isLibrary: Bool) async throws {
        try await store.transferLingQStreak(days: days, lastGoalWasToday: lastGoalWasToday)
        await refreshDisplay(isLibrary: isLibrary)
    }

    func statistics(for period: StudyPeriod, containing date: Date) async throws -> StudyStatistics {
        try await store.statistics(for: period, containing: date)
    }
}
