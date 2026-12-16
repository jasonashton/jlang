import Foundation
@testable import JlangReader
import XCTest

final class ActiveStudyTests: XCTestCase {
    func testVocabularyActivityTracksFirstMilestonesAndCurrentStatus() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"pies":{"meaning":"dog","status":"known"},"kot":{"meaning":"cat","status":"learning"}}"#.utf8)
            .write(to: directory.appendingPathComponent("word-cards.json"))
        let calendar = TestFixtures.studyCalendar
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 12)))
        let tuesday = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: monday))
        let wednesday = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: monday))
        let store = LibraryStore(directory: directory, calendar: calendar)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "PSA", on: monday)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "psa", on: monday)
        _ = try await store.saveWordCard(WordCard(status: .learned), for: "pies", on: monday)
        _ = try await store.saveWordCard(WordCard(status: .learned), for: "psa", on: tuesday)
        _ = try await store.saveWordCard(WordCard(status: .learned), for: "kot", on: tuesday)
        _ = try await store.saveWordCard(WordCard(status: .learned), for: "psom", on: tuesday)
        _ = try await store.saveWordCard(WordCard(meaning: "dog", status: .learned), for: "psom", on: tuesday)
        _ = try await store.saveWordCard(WordCard(status: .ignored), for: "Andrzej", on: tuesday)

        let reopened = LibraryStore(directory: directory, calendar: calendar)
        _ = try await reopened.saveWordCard(WordCard(status: .learning), for: "psom", on: wednesday)
        _ = try await reopened.saveWordCard(WordCard(status: .learned), for: "psom", on: wednesday)
        _ = try await reopened.saveWordCard(WordCard(status: .learning), for: "psa", on: wednesday)
        let first = try await reopened.statistics(for: .day, containing: monday, today: wednesday)
        XCTAssertEqual(first.totals.wordsAdded, 1)
        XCTAssertEqual(first.totals.newKnownWords, 0)
        let next = try await reopened.statistics(for: .day, containing: tuesday, today: wednesday)
        XCTAssertEqual(next.totals.wordsAdded, 1)
        XCTAssertEqual(next.totals.wordsLearned, 2)
        XCTAssertEqual(next.totals.newKnownWords, 3)
        let week = try await reopened.statistics(for: .week, containing: wednesday, today: wednesday)
        XCTAssertEqual(week.totals.wordsAdded, 2)
        XCTAssertEqual(week.totals.wordsLearned, 3)
        XCTAssertEqual(week.totals.newKnownWords, 3)
        XCTAssertEqual(week.learningWords, 1)
        XCTAssertEqual(week.knownWords, 3)
        XCTAssertEqual(week.activeDays, 3)
    }

    func testStreakAndPeriodBoundariesUseLocalCalendarDays() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = TestFixtures.studyCalendar
        func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }
        let december = try date("2025-12-31T20:00:00Z")
        let march7 = try date("2026-03-08T04:55:00Z")
        let march8 = try date("2026-03-09T03:55:00Z")
        let march9 = try date("2026-03-09T04:05:00Z")
        let march10 = try date("2026-03-11T03:55:00Z")
        let march11 = try date("2026-03-11T04:05:00Z")
        let store = LibraryStore(directory: directory, calendar: calendar)
        for (word, moment) in [("grudzień", december), ("sobota", march7), ("niedziela", march8), ("poniedziałek", march9)] {
            _ = try await store.saveWordCard(WordCard(status: .learning), for: word, on: moment)
        }
        let day = try await store.statistics(for: .day, containing: march8, today: march10)
        XCTAssertEqual(day.totals.wordsAdded, 1)
        XCTAssertEqual(day.currentStreak, 3)
        let week = try await store.statistics(for: .week, containing: march9, today: march10)
        XCTAssertEqual(week.totals.wordsAdded, 1)
        let year = try await store.statistics(for: .year, containing: march9, today: march11)
        XCTAssertEqual(year.totals.wordsAdded, 3)
        XCTAssertEqual(year.currentStreak, 0)
        XCTAssertEqual(year.longestStreak, 3)
        let all = try await store.statistics(for: .allTime, containing: march9, today: march11)
        XCTAssertEqual(all.totals.wordsAdded, 4)
    }

    func testStudyClockCreditsOnlyConfirmedTimeWithinTheCurrentReadingMode() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var clock = StudyClock()
        clock.begin(idleLimit: 60, date: start, uptime: 100)
        XCTAssertNil(clock.interact(date: start, uptime: 100))
        XCTAssertEqual(clock.interact(date: start + 40, uptime: 140)?.duration, 40)
        XCTAssertNil(clock.interact(date: start + 101, uptime: 201))
        XCTAssertEqual(clock.interact(date: start + 111, uptime: 211)?.duration, 10)
        clock.begin(idleLimit: nil, date: start + 112, uptime: 212)
        XCTAssertNil(clock.interact(date: start + 124, uptime: 224))
        clock.begin(idleLimit: 300, date: start + 125, uptime: 225)
        XCTAssertEqual(clock.interact(date: start + 425, uptime: 525)?.duration, 300)
        XCTAssertNil(clock.interact(date: start + 440, uptime: 530))
    }

    func testActiveStudyGoalPreservesExistingStreakAndAppliesChangesOnlyGoingForward() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = TestFixtures.studyCalendar
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 9, hour: 12)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let store = LibraryStore(directory: directory, calendar: calendar)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "wczoraj", on: yesterday)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "dzisiaj", on: today)
        let defaultGoal = try await store.enableActiveStudy(on: today)
        XCTAssertEqual(defaultGoal, .five)
        let existing = try await store.statistics(for: .day, containing: today, today: today)
        XCTAssertEqual(existing.currentStreak, 2)
        XCTAssertTrue(existing.todayKeepsStreak)
        XCTAssertEqual(existing.todayActiveSeconds, 0)

        _ = try await store.saveWordCard(WordCard(status: .learned), for: "jutro", on: tomorrow)
        try await store.recordActiveStudy(DateInterval(start: tomorrow, duration: 150))
        let pending = try await store.statistics(for: .day, containing: tomorrow, today: tomorrow)
        XCTAssertEqual(pending.currentStreak, 2)
        XCTAssertFalse(pending.todayKeepsStreak)
        XCTAssertEqual(pending.totals.newKnownWords, 1)
        XCTAssertEqual(pending.todayActiveSeconds, 150)
        try await store.setStudyGoal(.two, on: tomorrow)
        try await store.setStudyGoal(.sixty, on: tomorrow)
        let reopened = LibraryStore(directory: directory, calendar: calendar)
        let earned = try await reopened.statistics(for: .day, containing: tomorrow, today: tomorrow)
        XCTAssertEqual(earned.goal, .sixty)
        XCTAssertEqual(earned.currentStreak, 3)
        XCTAssertTrue(earned.todayKeepsStreak)
    }

    func testReadingAndReviewTimeShareTheGoalAcrossTheStudyDayCutoff() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = TestFixtures.studyCalendar
        let cutoff = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 9, hour: 3)))
        let store = LibraryStore(directory: directory, calendar: calendar)
        try await store.setStudyDayEnd(try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 180)), on: cutoff - 300)
        try await store.setStudyGoal(.two, on: cutoff - 300)
        try await store.recordActiveStudy(DateInterval(start: cutoff - 140, duration: 90), today: cutoff - 50)

        var review = StudyClock()
        review.begin(idleLimit: StudyClock.reviewIdleLimit, date: cutoff - 40, uptime: 100)
        let acrossCutoff = try XCTUnwrap(review.interact(date: cutoff + 10, uptime: 150))
        let progress = try await store.recordActiveStudy(acrossCutoff, today: cutoff + 10)
        XCTAssertEqual(progress.activeSeconds, 10)
        XCTAssertNil(review.interact(date: cutoff + 80, uptime: 220))
        let afterIdle = try XCTUnwrap(review.interact(date: cutoff + 95, uptime: 235))
        try await store.recordActiveStudy(afterIdle, today: cutoff + 95)

        let previousDate = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: cutoff))
        let previous = try await store.statistics(for: .day, containing: previousDate, today: cutoff + 95)
        XCTAssertEqual(previous.totals.activeSeconds, 130)
        XCTAssertEqual(previous.currentStreak, 1)
        XCTAssertFalse(previous.todayKeepsStreak)

        try await store.recordActiveStudy(DateInterval(start: cutoff + 100, duration: 95), today: cutoff + 195)
        let current = try await store.statistics(for: .day, containing: cutoff, today: cutoff + 195)
        XCTAssertEqual(current.todayActiveSeconds, 120)
        XCTAssertEqual(current.currentStreak, 2)
        XCTAssertTrue(current.todayKeepsStreak)
    }

    func testStudyTimeSplitsAtLocalMidnightAndExtendsImportedStreak() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = TestFixtures.studyCalendar
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9)))
        let store = LibraryStore(directory: directory, calendar: calendar)
        _ = try await store.enableActiveStudy(on: midnight - 120)
        try await store.setStudyGoal(.two, on: midnight - 120)
        try await store.transferLingQStreak(days: 997, lastGoalWasToday: false, on: midnight + 1)
        let liveProgress = try await store.recordActiveStudy(DateInterval(start: midnight - 60, duration: 180),
                                                            today: midnight + 150)
        let today = try await store.statistics(for: .day, containing: midnight, today: midnight + 150)
        let yesterday = try await store.statistics(for: .day, containing: midnight - 60, today: midnight + 150)
        XCTAssertEqual(today.totals.activeSeconds, 120)
        XCTAssertEqual(yesterday.totals.activeSeconds, 60)
        XCTAssertEqual(today.currentStreak, 998)
        XCTAssertTrue(today.todayKeepsStreak)
        XCTAssertEqual(liveProgress, today.dailyProgress)
        XCTAssertEqual(liveProgress, DailyStudyProgress(goal: .two, activeSeconds: 120))
    }

    func testStudyDayEndPersistsAndSplitsTimeAtTheConfiguredCutoff() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = TestFixtures.studyCalendar
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 9)))
        let cutoff = midnight + 3 * 3_600
        let afterMidnight = midnight + 30 * 60
        let dayEnd = try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 3 * 60))
        let store = LibraryStore(directory: directory, calendar: calendar)
        let defaultDayEnd = try await store.studyDayEnd()
        XCTAssertEqual(defaultDayEnd, .midnight)
        _ = try await store.enableActiveStudy(on: midnight - 120)
        try await store.setStudyGoal(.two, on: midnight - 120)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "przedtem", on: midnight + 60)
        try await store.setStudyDayEnd(dayEnd, on: midnight + 60)

        let reopened = LibraryStore(directory: directory, calendar: calendar)
        let savedDayEnd = try await reopened.studyDayEnd()
        XCTAssertEqual(savedDayEnd, dayEnd)
        _ = try await reopened.saveWordCard(WordCard(status: .learning), for: "nocą", on: afterMidnight)
        let overnight = try await reopened.recordActiveStudy(
            DateInterval(start: midnight - 60, duration: 120), today: afterMidnight
        )
        XCTAssertEqual(overnight.activeSeconds, 120)
        let live = try await reopened.statistics(for: .day, containing: midnight - 60, today: afterMidnight)
        XCTAssertEqual(live.currentStreak, 1)
        XCTAssertTrue(live.todayKeepsStreak)

        let next = try await reopened.recordActiveStudy(
            DateInterval(start: cutoff - 60, duration: 90), today: cutoff + 30
        )
        XCTAssertEqual(next.activeSeconds, 30)
        let previousDay = try await reopened.statistics(for: .day, containing: midnight - 60, today: cutoff)
        let newDay = try await reopened.statistics(for: .day, containing: midnight, today: cutoff)
        XCTAssertEqual(previousDay.totals.activeSeconds, 180)
        XCTAssertEqual(previousDay.totals.wordsAdded, 1)
        XCTAssertEqual(newDay.totals.wordsAdded, 1)
        XCTAssertEqual(newDay.currentStreak, 1)
        XCTAssertFalse(newDay.todayKeepsStreak)
    }

    func testStudyDayEndUsesLocalClockAcrossDaylightSavingChanges() throws {
        let calendar = TestFixtures.studyCalendar
        func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }

        let spring = try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 2 * 60 + 30))
        let beforeSpring = try date("2026-03-08T06:59:00Z")
        let springBoundary = try date("2026-03-08T07:00:00Z")
        XCTAssertEqual(spring.nextBoundary(after: beforeSpring, calendar: calendar), springBoundary)
        XCTAssertNotEqual(spring.studyDate(containing: beforeSpring, calendar: calendar),
                          spring.studyDate(containing: springBoundary, calendar: calendar))

        let fall = try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 60 + 30))
        let beforeFall = try date("2026-11-01T05:29:00Z")
        let firstFallBoundary = try date("2026-11-01T05:30:00Z")
        let repeatedHour = try date("2026-11-01T06:15:00Z")
        XCTAssertEqual(fall.nextBoundary(after: beforeFall, calendar: calendar), firstFallBoundary)
        XCTAssertEqual(fall.studyDate(containing: firstFallBoundary, calendar: calendar),
                       fall.studyDate(containing: repeatedHour, calendar: calendar))
    }
}
