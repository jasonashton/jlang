import Foundation
@testable import JlangReader
import XCTest

final class LibraryStoreTests: XCTestCase {
    func testListeningNavigationStopsWithinTheChapterAndSavesThePosition() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)
        let session = try await store.importBook(from: TestFixtures.writeBook(to: directory))
        let book = session.book
        let start = session.entry.position
        let next = try XCTUnwrap(book.position(after: start, withinChapter: true))
        XCTAssertEqual(next, ReadingPosition(chapter: start.chapter, sentence: start.sentence + 1))
        _ = try await store.move(to: next)
        let reopened = LibraryStore(directory: library)
        let resumed = try await reopened.resume()
        XCTAssertEqual(resumed?.entry.position, next)

        let last = ReadingPosition(chapter: 0, sentence: book.chapters[0].sentences.count - 1)
        XCTAssertNil(book.position(after: last, withinChapter: true))
        XCTAssertEqual(book.position(after: last), ReadingPosition(chapter: 1))
    }

    func testCatalogImportRecognizesAnEPUBAlreadyImportedFromFiles() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try TestFixtures.writeBook(to: directory)
        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)
        let original = try await store.importBook(from: source)
        let position = ReadingPosition(chapter: 1)
        _ = try await store.move(to: position, passing: nil)
        let listing = try JSONDecoder().decode(WolneLekturyBook.self, from: Data("""
            {
                "slug": "podroz", "title": "Podróż", "author": "Autor", "genre": "opowiadanie",
                "url": "https://wolnelektury.pl/katalog/lektura/podroz/",
                "href": "https://wolnelektury.pl/api/books/podroz/",
                "simple_thumb": "book/cover/podroz.jpg"
            }
            """.utf8))
        XCTAssertEqual(listing.thumbnailURL?.absoluteString, "https://wolnelektury.pl/media/book/cover/podroz.jpg")

        let imported = try await store.importBook(from: source, wolneLekturyBook: listing)
        XCTAssertEqual(imported.entry.id, original.entry.id)
        XCTAssertEqual(imported.entry.position, position)

        let relaunched = LibraryStore(directory: library)
        let books = try await relaunched.books()
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?.wolneLekturyURL, listing.url)
        try FileManager.default.removeItem(at: source)
        let reopened = try await relaunched.importBook(from: source, wolneLekturyBook: listing)
        XCTAssertEqual(reopened.entry.position, position)
    }

    func testReadingTimeRemainingUsesWordsFromCurrentSentenceThroughEndOfBook() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        let session = try await store.importBook(from: TestFixtures.writeBook(to: directory))
        let index = try ReadingWordIndex(book: session.book)
        let pace = ReadingPace(words: 60, seconds: 30)

        let first = try XCTUnwrap(index.timeRemaining(from: ReadingPosition(sentence: 1), at: pace))
        XCTAssertEqual(first.chapter, 3.5)
        XCTAssertEqual(first.book, 5)
        let last = try XCTUnwrap(index.timeRemaining(from: ReadingPosition(chapter: 1, sentence: 1), at: pace))
        XCTAssertEqual(last.chapter, 0.5)
        XCTAssertEqual(last.book, 0.5)
        XCTAssertNil(index.timeRemaining(from: ReadingPosition(chapter: 1, sentence: 2), at: pace))
        XCTAssertNil(index.timeRemaining(from: ReadingPosition(), at: ReadingPace(words: 10, seconds: 5)))
    }

    func testReadingActivitySurvivesRelaunchWithoutCountingBookmarksOrRetries() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try TestFixtures.writeBook(to: directory)
        let calendar = TestFixtures.studyCalendar
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let store = LibraryStore(directory: library, calendar: calendar)
        _ = try await store.importBook(from: source)

        let target = ReadingPosition(sentence: 2)
        _ = try await store.move(to: target, passing: 0..<2, readingSeconds: 10, on: day)
        _ = try await store.move(to: target, passing: 0..<2, readingSeconds: 10, on: day)
        _ = try await store.move(to: ReadingPosition(sentence: 1), on: day)
        _ = try await store.move(to: target, passing: 1..<2, on: day)
        _ = try await store.move(to: ReadingPosition(chapter: 1), on: day)
        _ = try await store.finish(passing: 0..<2, readingSeconds: 20, on: day)

        let reopened = LibraryStore(directory: library, calendar: calendar)
        let resumed = try await reopened.resume()
        XCTAssertEqual(resumed?.entry.finishedAt, day)
        _ = try await reopened.finish(passing: 0..<2, readingSeconds: 20, on: day)
        let stats = try await reopened.statistics(for: .day, containing: day, today: day)
        XCTAssertEqual(stats.totals.wordsRead, 10)
        XCTAssertEqual(stats.totals.sentencesRead, 5)
        XCTAssertEqual(stats.totals.readingPace, ReadingPace(words: 7, seconds: 30))
        XCTAssertEqual(stats.totals.readingPace.wordsPerMinute, 14)
        XCTAssertEqual(stats.currentStreak, 1)

        let later = try XCTUnwrap(calendar.date(byAdding: .day, value: 31, to: day))
        let historicalPace = try await reopened.readingPace(on: later)
        XCTAssertEqual(historicalPace, ReadingPace(words: 7, seconds: 30))
        _ = try await reopened.move(to: ReadingPosition(), on: later)
        _ = try await reopened.move(to: target, passing: 0..<2, readingSeconds: 40, on: later)
        let recentPace = try await reopened.readingPace(on: later)
        XCTAssertEqual(recentPace, ReadingPace(words: 4, seconds: 40))
    }

    func testMigratesLegacyActivityOutOfLibraryCatalogWithoutDataLoss() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(#"""
            {
              "entries": [],
              "encounteredForms": ["psa"],
              "wordEncounters": {"kot": 4},
              "readingActivity": {"20260308": {"words": 120, "sentences": 12, "pace": {"words": 120, "seconds": 60}}},
              "lingQStreak": {"days": 15, "lastStudyDay": 20260307}
            }
            """#.utf8).write(to: library.appendingPathComponent("library.json"))

        let calendar = TestFixtures.studyCalendar
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let store = LibraryStore(directory: library, calendar: calendar)
        let stats = try await store.statistics(for: .day, containing: day, today: day)
        XCTAssertEqual(stats.totals.wordsRead, 120)
        XCTAssertEqual(stats.currentStreak, 16)
        let psa = try await store.wordCard(for: "psa")
        XCTAssertEqual(psa.status, .encountered)
        let counts = try await store.vocabularyFrequencies(for: ["kot"])
        XCTAssertEqual(counts["kot"]?.seen, 4)

        // Verify activity moved to study-activity.json and library.json was slimmed.
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.appendingPathComponent("study-activity.json").path))
        let rawCatalog = try String(contentsOf: library.appendingPathComponent("library.json"), encoding: .utf8)
        XCTAssertFalse(rawCatalog.contains("wordEncounters"))
        XCTAssertFalse(rawCatalog.contains("readingActivity"))

        // Reopen from disk to verify persistence after migration.
        let reopened = LibraryStore(directory: library, calendar: calendar)
        let persisted = try await reopened.statistics(for: .day, containing: day, today: day)
        XCTAssertEqual(persisted.totals.wordsRead, 120)
        XCTAssertEqual(persisted.currentStreak, 16)
    }

    func testCloseBookAndInvalidSessionThrowTypedErrorsAndCreateMissingDirectory() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nonexistent = directory.appendingPathComponent("nested/new-store")
        let store = LibraryStore(directory: nonexistent)

        try await store.closeBook()
        XCTAssertTrue(FileManager.default.fileExists(atPath: nonexistent.appendingPathComponent("library.json").path))

        do {
            _ = try await store.move(to: ReadingPosition())
            XCTFail("Expected noActiveSession")
        } catch let error as LibraryStoreError {
            XCTAssertEqual(error, .noActiveSession)
        }
    }

    func testPaginationSearchMatchesLinearReferenceAcrossEdgeCases() {
        let weights = [3, 5, 2, 12, 1, 1, 1, 4, 4, 2, 8, 2, 2, 2, 2, 15, 3]
        let capacity = 10
        let pages = PaginationSearch.paginate(count: weights.count) { range in
            weights[range].reduce(0, +) <= capacity
        }
        // Single item > capacity still occupies its own page.
        XCTAssertEqual(pages, [0..<3, 3..<4, 4..<8, 8..<10, 10..<12, 12..<15, 15..<16, 16..<17])
        XCTAssertEqual(PaginationSearch.paginate(count: 0) { _ in true }, [])
        XCTAssertEqual(PaginationSearch.paginate(count: 5) { _ in true }, [0..<5])
        XCTAssertEqual(PaginationSearch.paginate(count: 3) { _ in false }, [0..<1, 1..<2, 2..<3])
    }
}
