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
        try await store.saveWordCard(WordCard(status: .learning), for: "zamek")

        let single = try await store.reviewCards(for: "długopis")
        XCTAssertEqual(single.map(\.meaning), ["ballpoint pen"])

        let senses = try await store.reviewCards(for: "zamek")
        XCTAssertTrue(senses.contains { $0.meaning == "lock" })
        let castle = try XCTUnwrap(senses.first { $0.meaning == "castle" })
        let graded = try await store.gradeReview(castle, .recalled, id: UUID())
        let reopened = LibraryStore(directory: folder)
        let persisted = try await reopened.reviewCards(for: "zamek")
        XCTAssertEqual(persisted, [graded])
        let word = try await reopened.wordCard(for: "zamek")
        XCTAssertTrue(word.meaning.isEmpty)
    }
}
