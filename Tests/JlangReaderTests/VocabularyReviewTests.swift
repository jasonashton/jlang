import Foundation
import XCTest
@testable import JlangReader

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
}
