import Foundation
@testable import JlangReader
import XCTest

final class BookCoverageTests: XCTestCase {
    func testBookVocabularyCoverageCountsOccurrencesAndRefreshesPersistedResults() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try TestFixtures.writeBook(to: directory, firstHeading: "Początek początek początkiem")
        let store = LibraryStore(directory: library)
        let book = try await store.importBook(from: source).entry
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.saveWordCard(WordCard(status: .learned), for: "POCZĄTEK", on: day)
        try await store.saveWordCard(WordCard(status: .ignored), for: "noc", on: day)
        try await store.saveWordCard(WordCard(status: .learning), for: "początkiem", on: day)

        let initial = try await store.bookVocabularyCoverage(for: book, on: day)
        XCTAssertEqual(initial.knownWords, 2)
        XCTAssertEqual(initial.totalWords, 12)
        let reopened = LibraryStore(directory: library)
        let cache = await reopened.cachedBookVocabularyCoverage()
        XCTAssertEqual(cache[BookVocabularyCoverage.key(for: book)], initial)

        let later = day.addingTimeInterval(60)
        try await reopened.saveWordCard(WordCard(status: .learned), for: "gęślą", on: later)
        let fresh = try await reopened.bookVocabularyCoverage(for: book, on: later)
        XCTAssertEqual(fresh, initial)
        let manual = try await reopened.bookVocabularyCoverage(for: book, force: true, on: later)
        XCTAssertEqual(manual.knownWords, 3)
        XCTAssertEqual(manual.checkedAt, later)

        let nextDay = later.addingTimeInterval(24 * 60 * 60)
        try await reopened.saveWordCard(WordCard(status: .ignored), for: "początek", on: nextDay)
        let expired = try await reopened.bookVocabularyCoverage(for: book, on: nextDay)
        XCTAssertEqual(expired.knownWords, 1)
        XCTAssertEqual(expired.totalWords, 10)
        XCTAssertEqual(expired.checkedAt, nextDay)
    }

    func testWolneLekturyCoverageUsesInjectedDownloaderAndCachesWordFrequencies() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = try TestFixtures.writeBook(to: directory, name: "remote.epub")
        let downloadCount = LockedCounter()
        let store = LibraryStore(directory: directory.appendingPathComponent("library")) { _ in
            downloadCount.increment()
            let copy = directory.appendingPathComponent(UUID().uuidString + ".epub")
            try FileManager.default.copyItem(at: sample, to: copy)
            return copy
        }
        let listing = try JSONDecoder().decode(WolneLekturyBook.self, from: Data("""
            {
                "slug": "podroz", "title": "Podróż", "author": "Autor", "genre": "Powieść",
                "url": "https://wolnelektury.pl/katalog/lektura/podroz/",
                "href": "https://wolnelektury.pl/api/books/podroz/"
            }
            """.utf8))
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.saveWordCard(WordCard(status: .learned), for: "noc", on: day)

        let first = try await store.bookVocabularyCoverage(for: listing, on: day)
        XCTAssertEqual(first.knownWords, 1)
        XCTAssertEqual(downloadCount.value, 1)

        // Forced refresh should reuse the cached word-frequency index without re-downloading.
        try await store.saveWordCard(WordCard(status: .learned), for: "wracamy", on: day + 60)
        let second = try await store.bookVocabularyCoverage(for: listing, force: true, on: day + 60)
        XCTAssertEqual(second.knownWords, 2)
        XCTAssertEqual(downloadCount.value, 1)
    }

    func testVocabularyFrequenciesCombineNewEncountersAndExistingBooks() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(#"{"entries":[],"encounteredForms":["psa"]}"#.utf8)
            .write(to: library.appendingPathComponent("library.json"))
        let secondDirectory = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: false)
        let source = try TestFixtures.writeBook(to: directory)
        let second = try TestFixtures.writeBook(to: secondDirectory, addNavigation: true)
        let store = LibraryStore(directory: library)
        let first = try await store.importBook(from: source)
        let forms: Set<String> = ["zażółć", "wracamy", "psa", "psu", "no-match-xyz"]
        let oneBook = try await store.vocabularyFrequencies(for: forms)
        XCTAssertEqual(oneBook["zażółć"]?.libraryOccurrences, 1)

        _ = try await store.importBook(from: second)
        _ = try await store.importBook(from: source)
        let target = try XCTUnwrap(first.book.position(after: ReadingPosition(sentence: 1)))
        _ = try await store.move(to: target, passing: 0..<2)
        _ = try await store.move(to: target, passing: 0..<2)
        _ = try await store.move(to: ReadingPosition(sentence: 1))
        _ = try await store.move(to: target, passing: 1..<2)

        let reopened = LibraryStore(directory: library)
        let counts = try await reopened.vocabularyFrequencies(for: forms)
        XCTAssertEqual(counts["zażółć"]?.seen, 2)
        XCTAssertEqual(counts["zażółć"]?.libraryOccurrences, 2)
        XCTAssertEqual(counts["zażółć"]?.books, 2)
        XCTAssertEqual(counts["wracamy"]?.seen, 0)
        XCTAssertEqual(counts["wracamy"]?.books, 2)
        XCTAssertEqual(counts["psa"]?.seen, 0)
        XCTAssertEqual(counts["psu"]?.books, 0)
        XCTAssertEqual(counts["psa"]?.fictionPerMillion, 65.83)
        XCTAssertEqual(counts["psu"]?.fictionPerMillion, 5.91)
        XCTAssertNil(counts["no-match-xyz"]?.fictionPerMillion)
        XCTAssertEqual(counts["no-match-xyz"]?.importance, 0)
        XCTAssertGreaterThan(counts["psa"]?.importance ?? 0, counts["psu"]?.importance ?? 0)
        let legacy = try await reopened.wordCard(for: "psa")
        let newlySeen = try await reopened.wordCard(for: "zażółć")
        XCTAssertEqual(legacy.status, .encountered)
        XCTAssertEqual(newlySeen.status, .encountered)
        XCTAssertGreaterThan(counts["zażółć"]?.importance ?? 0, counts["wracamy"]?.importance ?? 0)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
