import Foundation
import FSRS
@testable import JlangReader
import XCTest

final class VocabularyReviewTests: XCTestCase {
    func testKnownWordReturnsForReviewAfterRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let store = LibraryStore(directory: folder)
        try await store.saveWordCard(WordCard(meaning: "dog", status: .learning), for: "PSA")

        let available = try await store.reviewCards(for: "psa")
        let card = try XCTUnwrap(available.first)
        XCTAssertEqual(card.meaning, "dog")
        XCTAssertNil(card.due)

        let eventID = UUID()
        let first = try await store.gradeReview(card, .recalled, id: eventID, on: start)
        XCTAssertEqual(first.due, start + 600)
        let repeated = try await store.gradeReview(card, .recalled, id: eventID, on: start)
        XCTAssertEqual(repeated, first)
        let graduated = try await store.gradeReview(first, .recalled, id: UUID(), on: start + 600)
        let nextReview = try XCTUnwrap(graduated.due)
        XCTAssertGreaterThanOrEqual(nextReview, start + 600 + 86_400)
        try await store.saveWordCard(WordCard(meaning: "dog", status: .learned), for: "psa")

        let reopened = LibraryStore(directory: folder)
        let persisted = try await reopened.reviewCards(for: "psa")
        let due = try XCTUnwrap(persisted.first)
        XCTAssertEqual(due, graduated)

        let failed = try await reopened.gradeReview(due, .forgot, id: UUID(), on: nextReview)
        XCTAssertEqual(failed.due, nextReview + 600)
        let known = try await reopened.wordCard(for: "psa")
        XCTAssertEqual(known.status, .learned)
    }

    func testDictionarySuppliesReviewMeaningsWithoutEditingVocabulary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        try await store.saveWordCard(WordCard(status: .learning), for: "długopis")
        let example = VocabularySource(bookTitle: "Przykład", sentence: "Zamek stoi na wzgórzu.")
        try await store.saveWordCard(WordCard(status: .learning), for: "zamek", source: example)

        let single = try await store.reviewCards(for: "długopis")
        XCTAssertEqual(single.map(\.meaning), ["ballpoint pen"])

        let senses = try await store.reviewCards(for: "zamek")
        XCTAssertTrue(senses.contains { $0.meaning == "lock" })
        let ambiguous = try await store.ambiguousReviewWords(rankedWords: ["długopis", "zamek"], limit: 25)
        XCTAssertEqual(ambiguous, ["zamek"])
        let context = try await store.reviewExample(for: "ZAMEK")
        XCTAssertEqual(context, example)
        let castle = try XCTUnwrap(senses.first { $0.meaning == "castle" })
        let graded = try await store.gradeReview(castle, .recalled, id: UUID(), newLimit: 5)
        let reopened = LibraryStore(directory: folder)
        let persisted = try await reopened.reviewCards(for: "zamek")
        XCTAssertEqual(persisted, [graded])
        let word = try await reopened.wordCard(for: "zamek")
        XCTAssertTrue(word.meaning.isEmpty)
        let remaining = try await reopened.ambiguousReviewWords(rankedWords: ["zamek"], limit: 25)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testQueueUsesOneBudgetPerStudyDayAndServesDueCardsFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let store = LibraryStore(directory: folder, calendar: calendar)
        let midnight = Date(timeIntervalSince1970: 1_800_057_600)
        let cutoff = midnight + 3 * 3_600
        try await store.setStudyDayEnd(try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 180)), on: midnight)
        for word in ["zamek", "długopis", "rower"] {
            try await store.saveWordCard(WordCard(status: .learning), for: word)
        }
        let ranked = ["zamek", "długopis", "rower"]
        let first = try await store.nextReview(rankedWords: ranked, newLimit: 1, on: midnight - 60)
        XCTAssertEqual(first?.id, "długopis")
        let card = try XCTUnwrap(first?.card)
        _ = try await store.gradeReview(card, .recalled, id: UUID(), on: midnight - 60, newLimit: 1)

        let beforeDue = try await store.nextReview(rankedWords: ranked, newLimit: 1, on: midnight)
        XCTAssertNil(beforeDue)
        let due = try await store.nextReview(rankedWords: ranked, newLimit: 1, on: cutoff)
        XCTAssertEqual(due?.id, "długopis")
        _ = try await store.gradeReview(try XCTUnwrap(due?.card), .recalled, id: UUID(), on: cutoff, newLimit: 1)
        let next = try await store.nextReview(rankedWords: ranked, newLimit: 1, on: cutoff)
        XCTAssertEqual(next?.id, "rower")
        let previousDay = try await store.reviewProgress(on: midnight)
        XCTAssertEqual(previousDay, VocabularyReviewProgress(reviewed: 1, recalled: 1))
        let today = try await store.reviewProgress(on: cutoff)
        XCTAssertEqual(today, VocabularyReviewProgress(reviewed: 1, recalled: 1))
    }

    func testReviewShowsInflectionAndPrefersTheSavedExample() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        let example = VocabularySource(bookTitle: "Przykład", sentence: "Zrobił obiad.")
        try await store.saveWordCard(WordCard(status: .learning), for: "zrobił", source: example)
        let choices = try await store.reviewCards(for: "zrobił")
        let card = try XCTUnwrap(choices.first { $0.meaning == "to make" })
        let details = try await store.reviewDetails(for: card)
        XCTAssertEqual(details.headword, "zrobić")
        XCTAssertEqual(details.partOfSpeech, "Verb")
        XCTAssertTrue(details.inflections.contains { $0.contains("Past tense form") && $0.contains("perfective") })
        XCTAssertEqual(details.example, example)
    }

    func testReviewFindsAnExactExampleInAnImportedBook() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        _ = try await store.importBook(from: TestFixtures.writeBook(to: directory))
        try await store.saveWordCard(WordCard(meaning: "night", status: .learning), for: "noc")
        let choices = try await store.reviewCards(for: "noc")
        let details = try await store.reviewDetails(for: XCTUnwrap(choices.first))
        XCTAssertEqual(details.example, VocabularySource(bookTitle: "Podróż", sentence: "Nadchodzi noc."))

        try await store.saveWordCard(WordCard(meaning: "a custom gloss", status: .learning), for: "nad")
        let partial = try await store.reviewCards(for: "nad")
        let partialDetails = try await store.reviewDetails(for: XCTUnwrap(partial.first))
        XCTAssertNil(partialDetails.example)
    }

    func testReviewEventsRecordReplayMetadataAndReproduceFSRSState() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.saveWordCard(WordCard(meaning: "forest", status: .learning), for: "las")

        let initialCards = try await store.reviewCards(for: "las")
        let initial = try XCTUnwrap(initialCards.first)
        // Again on a new card enters the 1-minute learning step.
        let step1 = try await store.gradeReview(initial, .forgot, id: UUID(), on: t0)
        XCTAssertEqual(step1.due, t0 + 60)
        // Good advances to the 10-minute learning step.
        let step2 = try await store.gradeReview(step1, .recalled, id: UUID(), on: t0 + 60)
        XCTAssertEqual(step2.due, t0 + 60 + 600)
        // Second Good graduates to day-based review.
        let graduated = try await store.gradeReview(step2, .recalled, id: UUID(), on: t0 + 660)
        let due = try XCTUnwrap(graduated.due)
        XCTAssertGreaterThanOrEqual(due, t0 + 660 + 86_400)
        // Lapse on review enters 10-minute relearning step; repeated Again stays at 10 minutes.
        let lapsed = try await store.gradeReview(graduated, .forgot, id: UUID(), on: due)
        XCTAssertEqual(lapsed.due, due + 600)
        let lapsedAgain = try await store.gradeReview(lapsed, .forgot, id: UUID(), on: due + 600)
        XCTAssertEqual(lapsedAgain.due, due + 1_200)

        let raw = try Data(contentsOf: folder.appendingPathComponent("vocabulary-reviews.json"))
        let history = try JSONDecoder().decode(VocabularyReviewHistory.self, from: raw)
        let entry = try XCTUnwrap(history.entries["las"])
        XCTAssertEqual(entry.events.count, 5)
        XCTAssertEqual(entry.events[0].previousState, .new)
        XCTAssertEqual(entry.events[0].resultingState, .learning)
        XCTAssertEqual(entry.events[2].resultingState, .review)
        XCTAssertEqual(entry.events[3].resultingState, .relearning)
        XCTAssertEqual(entry.state.lapses, 1)

        // Replaying recorded events reproduces the persisted FSRS state and due date.
        let replayed = try XCTUnwrap(try history.replay(entry))
        XCTAssertEqual(replayed, entry.state)
    }

    func testReviewErrorPathsAndIgnoredWordExclusion() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.saveWordCard(WordCard(meaning: "cat", status: .learning), for: "kot")
        try await store.saveWordCard(WordCard(meaning: "dog", status: .learning), for: "pies")

        let catCards = try await store.reviewCards(for: "kot")
        let cat = try XCTUnwrap(catCards.first)
        let scheduled = try await store.gradeReview(cat, .recalled, id: UUID(), on: start, newLimit: 1)

        // Grading before due throws .notDue
        do {
            _ = try await store.gradeReview(scheduled, .recalled, id: UUID(), on: start + 30)
            XCTFail("Expected notDue")
        } catch let error as VocabularyReviewError {
            XCTAssertEqual(error, .notDue)
        }

        // Grading stale card throws .cardChanged
        do {
            _ = try await store.gradeReview(cat, .recalled, id: UUID(), on: start + 600)
            XCTFail("Expected cardChanged")
        } catch let error as VocabularyReviewError {
            XCTAssertEqual(error, .cardChanged)
        }

        // Introducing another new card past daily limit throws .dailyLimitReached
        let dogCards = try await store.reviewCards(for: "pies")
        let dog = try XCTUnwrap(dogCards.first)
        do {
            _ = try await store.gradeReview(dog, .recalled, id: UUID(), on: start + 60, newLimit: 1)
            XCTFail("Expected dailyLimitReached")
        } catch let error as VocabularyReviewError {
            XCTAssertEqual(error, .dailyLimitReached)
        }

        // Ignored words disappear from enrolledReviews and reviewCards
        try await store.saveWordCard(WordCard(meaning: "cat", status: .ignored), for: "kot")
        let enrolledAfterIgnore = try await store.enrolledReviews()
        XCTAssertTrue(enrolledAfterIgnore.isEmpty)
        let cardsAfterIgnore = try await store.reviewCards(for: "kot")
        XCTAssertTrue(cardsAfterIgnore.isEmpty)
    }

    func testReviewHandlesUTCMidnightRolloverAndBackwardsClockSafely() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(directory: folder, calendar: TestFixtures.studyCalendar)
        try await store.saveWordCard(WordCard(meaning: "night", status: .learning), for: "noc")
        let iso = ISO8601DateFormatter()
        // 19:58 New York EST = 00:58 UTC -> test crossing UTC midnight on same local study day.
        let beforeUTCMidnight = try XCTUnwrap(iso.date(from: "2026-03-08T23:55:00Z"))
        let afterUTCMidnight = try XCTUnwrap(iso.date(from: "2026-03-09T00:05:00Z"))

        let initialCards = try await store.reviewCards(for: "noc")
        let initial = try XCTUnwrap(initialCards.first)
        let first = try await store.gradeReview(initial, .recalled, id: UUID(), on: beforeUTCMidnight)
        XCTAssertEqual(first.due, beforeUTCMidnight + 600)
        let second = try await store.gradeReview(first, .recalled, id: UUID(), on: afterUTCMidnight)
        XCTAssertNotNil(second.due)
        // Both reviews happened on the same New York local study day (2026-03-08).
        let progress = try await store.reviewProgress(on: afterUTCMidnight)
        XCTAssertEqual(progress, VocabularyReviewProgress(reviewed: 2, recalled: 2))

        // Backwards clock: reviewing at an earlier timestamp than due throws .notDue,
        // and reviewProgress(on:) ignores events timestamped after `date`.
        do {
            _ = try await store.gradeReview(second, .recalled, id: UUID(), on: beforeUTCMidnight - 60)
            XCTFail("Expected notDue on backwards clock")
        } catch let error as VocabularyReviewError {
            XCTAssertEqual(error, .notDue)
        }
        let earlierProgress = try await store.reviewProgress(on: beforeUTCMidnight)
        XCTAssertEqual(earlierProgress, VocabularyReviewProgress(reviewed: 1, recalled: 1))

        // Unsupported scheduler or future schema version throws typed error rather than generic CocoaError.
        let badHistory = Data(#"{"schedulerVersion":"future-v99","parameters":{},"entries":{}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(VocabularyReviewHistory.self, from: badHistory)) { error in
            XCTAssertEqual(error as? VocabularyReviewError, .unsupportedSchedulerVersion("future-v99"))
        }
        let futureSchema = Data(#"{"schemaVersion":99,"schedulerVersion":"swift-fsrs 6.0.0 / FSRS-6","parameters":{},"entries":{}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(VocabularyReviewHistory.self, from: futureSchema)) { error in
            XCTAssertEqual(error as? VocabularyReviewError, .unsupportedSchedulerVersion("schema v99"))
        }
    }

    func testLegacyV1ReviewHistoryDecodesUpgradesSchemaAndReplays() async throws {
        let folder = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let params = FSRSParameters(requestRetention: 0.9, w: FSRSDefaults.defaultWv6, enableFuzz: false,
                                    enableShortTerm: true, learningSteps: ["1m", "10m"], relearningSteps: ["10m"])
        let initial = FSRSDefaults().createEmptyCard(now: t0)
        let step1 = try FSRS(parameters: params).next(card: initial, now: t0, grade: .good).card
        let legacyEventID = UUID()

        // Encode a v1-shaped vocabulary-reviews.json (no schemaVersion, no v2 Event fields).
        let legacyPayload: [String: Any] = [
            "schedulerVersion": VocabularyReviewHistory.defaultSchedulerVersion,
            "parameters": try JSONSerialization.jsonObject(with: JSONEncoder().encode(params)),
            "entries": [
                "pies": [
                    "meaning": "dog",
                    "headword": "pies",
                    "state": try JSONSerialization.jsonObject(with: JSONEncoder().encode(step1)),
                    "events": [[
                        "id": legacyEventID.uuidString,
                        "date": t0.timeIntervalSinceReferenceDate,
                        "grade": "recalled",
                        "due": step1.due.timeIntervalSinceReferenceDate
                    ]]
                ]
            ]
        ]
        try JSONSerialization.data(withJSONObject: legacyPayload)
            .write(to: folder.appendingPathComponent("vocabulary-reviews.json"))

        let store = LibraryStore(directory: folder)
        try await store.saveWordCard(WordCard(meaning: "dog", status: .learning), for: "pies")
        let cards = try await store.reviewCards(for: "pies")
        let card = try XCTUnwrap(cards.first)
        XCTAssertEqual(card.due, step1.due)

        // Grading a new review upgrades schemaVersion to 2 and appends enriched metadata.
        let graduated = try await store.gradeReview(card, .recalled, id: UUID(), on: step1.due)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(graduated.due), step1.due + 86_400)

        let raw = try Data(contentsOf: folder.appendingPathComponent("vocabulary-reviews.json"))
        let upgraded = try JSONDecoder().decode(VocabularyReviewHistory.self, from: raw)
        XCTAssertEqual(upgraded.schemaVersion, VocabularyReviewHistory.currentSchemaVersion)
        let entry = try XCTUnwrap(upgraded.entries["pies"])
        XCTAssertEqual(entry.events.count, 2)
        XCTAssertNil(entry.events[0].previousState)
        XCTAssertEqual(entry.events[1].resultingState, .review)
        XCTAssertEqual(try upgraded.replay(entry), entry.state)
    }
}
