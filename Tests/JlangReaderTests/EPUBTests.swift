import Foundation
@testable import JlangReader
import XCTest

final class EPUBTests: XCTestCase {
    func testImportSpineAndResumeAfterRelaunch() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try TestFixtures.writeBook(to: directory)
        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)

        let opened = try await store.importBook(from: source)
        XCTAssertEqual(opened.book.title, "Podróż")
        XCTAssertEqual(opened.book.author, "Autor")
        XCTAssertEqual(opened.book.chapters.map(\.id), ["chapter1", "chapter2"])
        let firstChapter = opened.book.chapters[0]
        XCTAssertEqual(firstChapter.title, "Początek")
        XCTAssertEqual(firstChapter.sentences, ["Początek", "Zażółć gęślą jaźń.", "Potem odpocznij!", "To koniec."])
        XCTAssertEqual(opened.book.positions(matching: " pOTEM   odpocznij "), [ReadingPosition(sentence: 2)])
        XCTAssertEqual(firstChapter.paragraphStarts, [0, 1, 3])
        XCTAssertEqual(Array(firstChapter.sentences(inParagraph: 1)), ["Zażółć gęślą jaźń.", "Potem odpocznij!"])
        XCTAssertEqual(opened.book.position(after: ReadingPosition(chapter: 0, sentence: 3)), ReadingPosition(chapter: 1))
        XCTAssertEqual(opened.book.position(before: ReadingPosition(chapter: 1)), ReadingPosition(chapter: 0, sentence: 3))
        XCTAssertNotNil(store.coverURL(for: opened.entry))

        let target = ReadingPosition(chapter: 1, sentence: 1)
        let moved = try await store.move(to: target)
        XCTAssertEqual(moved.entry.sentenceNumber, 6)
        let relaunched = LibraryStore(directory: library)
        let resumed = try await relaunched.resume()
        XCTAssertEqual(resumed?.entry.position, target)
        XCTAssertEqual(resumed?.book.chapters[1].sentences[1], "Wracamy.")

        let duplicate = try await relaunched.importBook(from: source)
        let books = try await relaunched.books()
        XCTAssertEqual(duplicate.entry.position, target)
        XCTAssertEqual(books.count, 1)
        try await relaunched.closeBook()
        let libraryRelaunch = LibraryStore(directory: library)
        let active = try await libraryRelaunch.resume()
        XCTAssertNil(active)
        let reopened = try await libraryRelaunch.open(opened.entry.id)
        XCTAssertEqual(reopened.entry.position, target)
    }

    func testInvalidEPUBDoesNotAddABook() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("invalid.epub")
        try Data("Not a ZIP archive".utf8).write(to: source)
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))

        do {
            _ = try await store.importBook(from: source)
            XCTFail("An invalid EPUB should fail")
        } catch let error as EPUBError {
            guard case .invalidArchive = error else { return XCTFail("Unexpected error: \(error)") }
        }
        let books = try await store.books()
        XCTAssertTrue(books.isEmpty)
    }

    func testNavigationAnchorsSplitChaptersWithoutMovingAnExistingBookmark() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try TestFixtures.writeBook(to: directory, addNavigation: true)
        let store = LibraryStore(directory: library)
        let opened = try await store.importBook(from: source)
        XCTAssertEqual(opened.book.chapters.prefix(2).map(\.title), ["Rozdział pierwszy", "Rozdział drugi"])
        let target = ReadingPosition(chapter: 1)
        let moved = try await store.move(to: target)
        XCTAssertEqual(moved.entry.sentenceNumber, 4)

        let textURL = library.appendingPathComponent(opened.entry.id).appendingPathComponent("text.json")
        var text = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: textURL)) as? [String: Any])
        text.removeValue(forKey: "includesNavigation")
        var chapters = try XCTUnwrap(text["chapters"] as? [[String: Any]])
        chapters[0]["sentences"] = opened.book.chapters[0].sentences + opened.book.chapters[1].sentences
        chapters[0]["paragraphStarts"] = [0, 1, 3]
        chapters.remove(at: 1)
        text["chapters"] = chapters
        try JSONSerialization.data(withJSONObject: text).write(to: textURL)

        let indexURL = library.appendingPathComponent("library.json")
        var index = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [String: Any])
        var entries = try XCTUnwrap(index["entries"] as? [[String: Any]])
        entries[0]["position"] = ["chapter": 0, "sentence": 3]
        index["entries"] = entries
        try JSONSerialization.data(withJSONObject: index).write(to: indexURL)

        let reopenedStore = LibraryStore(directory: library)
        let resumed = try await reopenedStore.resume()
        let result = try XCTUnwrap(resumed)
        XCTAssertEqual(result.entry.position, target)
        XCTAssertEqual(result.book.chapters[target.chapter].sentences[target.sentence], "To koniec.")
        let details = try await reopenedStore.details(for: opened.entry.id)
        XCTAssertEqual(details.chapterTitle, "Rozdział drugi")
        XCTAssertEqual(details.chapterSentenceCount, 1)
    }

    func testEPUB3NavCoverReferenceHTMLEntitiesAndRelativePaths() throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try TestFixtures.writeArchive([
            "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
            "OEBPS/content.opf": """
                <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
                  <metadata>
                    <dc:title>Nowela</dc:title>
                    <dc:language>pl</dc:language>
                    <dc:identifier>urn:isbn:978-83-288-0001-4</dc:identifier>
                  </metadata>
                  <manifest>
                    <item id="nav" href="nav/toc.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                    <item id="coverPage" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
                    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
                    <item id="extra" href="text/extra.xhtml" media-type="application/xhtml+xml"/>
                  </manifest>
                  <spine>
                    <itemref idref="ch1"/>
                    <itemref idref="extra" linear="no"/>
                  </spine>
                  <guide>
                    <reference type="cover" href="text/cover.xhtml"/>
                  </guide>
                </package>
                """,
            "OEBPS/nav/toc.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
                  <body>
                    <nav epub:type="toc"><ol>
                      <li><a href="../text/ch1.xhtml#part1">Część pierwsza</a></li>
                      <li><a href="../text/ch1.xhtml#part2">Część druga</a></li>
                    </ol></nav>
                  </body>
                </html>
                """,
            "OEBPS/text/cover.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <body><img src="../images/front.jpg"/></body>
                </html>
                """,
            "OEBPS/images/front.jpg": "jpg-bytes",
            "OEBPS/text/ch1.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <body>
                    <p id="part1">&bdquo;Cześć&rdquo; &mdash; powiedział&nbsp;Jan.</p>
                    <p id="part2">Koniec&hellip;</p>
                  </body>
                </html>
                """,
            "OEBPS/text/extra.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml"><body><p>Pominięte.</p></body></html>
                """
        ], to: directory.appendingPathComponent("epub3.epub"))

        let imported = try EPUB.read(from: url, fallbackTitle: "Fallback")
        XCTAssertEqual(imported.book.title, "Nowela")
        XCTAssertEqual(imported.book.language, "pl")
        XCTAssertEqual(imported.book.chapters.map(\.title), ["Część pierwsza", "Część druga"])
        XCTAssertEqual(imported.book.chapters[0].sentences, ["„Cześć” — powiedział Jan."])
        XCTAssertEqual(imported.book.chapters[1].sentences, ["Koniec…"])
        XCTAssertEqual(imported.cover, Data("jpg-bytes".utf8))
    }

    func testEmptyEPUBThrowsEmptyBookError() throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try TestFixtures.writeArchive([
            "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
            "content.opf": """
                <package xmlns="http://www.idpf.org/2007/opf">
                  <manifest><item id="ch1" href="empty.xhtml" media-type="application/xhtml+xml"/></manifest>
                  <spine><itemref idref="ch1"/></spine>
                </package>
                """,
            "empty.xhtml": "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>   </p></body></html>"
        ], to: directory.appendingPathComponent("empty.epub"))

        XCTAssertThrowsError(try EPUB.read(from: url, fallbackTitle: "Empty")) { error in
            guard case EPUBError.emptyBook = error else {
                return XCTFail("Expected emptyBook, got \(error)")
            }
        }
    }
}
