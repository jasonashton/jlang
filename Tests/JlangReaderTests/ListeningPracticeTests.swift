import Foundation
@testable import JlangReader
import XCTest

final class ListeningPracticeTests: XCTestCase {
    func testPassagesRespectParagraphsAndBookmark() {
        let chapter = Chapter(id: "a", title: "Title", sentences: ["Title", "A", "B", "C", "D", "E", "F", "G", "H"],
                              paragraphStarts: [0, 1, 6])
        let book = Book(title: "Book", author: nil, chapters: [chapter], isbn: nil, language: "pl", includesNavigation: false)
        XCTAssertEqual(ListeningPassage.passages(in: book, before: 9).map(\.text), ["A B C", "D E", "F G"])
        XCTAssertTrue(ListeningPassage.passages(in: book, before: 1).isEmpty)
    }

    func testPracticeDoesNotReopenBookOrMoveBookmark() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory.appending(path: "library"))
        let imported = try await store.importBook(from: TestFixtures.writeBook(to: directory))
        _ = try await store.move(to: ReadingPosition(chapter: 1))
        try await store.closeBook()
        let before = try await store.books()
        let passages = try await store.listeningPassages(for: imported.entry.id)
        XCTAssertFalse(passages.isEmpty)
        XCTAssertTrue(passages.allSatisfy { $0.chapter == 0 })
        // A jump without any journal events still includes earlier paragraphs.
        XCTAssertEqual(passages.last?.text, "To koniec.")
        let after = try await store.books()
        let resumed = try await store.resume()
        XCTAssertEqual(before, after)
        XCTAssertNil(resumed)
    }

    func testQuestionChecksEvidenceAndDistinctChoices() throws {
        func make(_ choices: [String], quote: String = "Anna got the bike") -> ListeningQuestion? {
            ListeningQuestion(prompt: "Who got the bike?", correct: "Anna", alternatives: choices,
                              evidence: quote, translation: "Anna got the bike from Kuba.")
        }
        XCTAssertNil(make(["Anna.", "Jan"]))
        XCTAssertNil(make(["Jan", "Kuba"], quote: "Jan got the bike"))
        XCTAssertNil(make(["Jan"]))
        for _ in 0..<20 {
            let q = try XCTUnwrap(make(["Jan", "Kuba"]))
            XCTAssertEqual(q.options[q.answer], "Anna")
        }
    }
}
