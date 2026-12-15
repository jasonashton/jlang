import Foundation
import JlangReader
import XCTest
import ZIPFoundation

final class ReaderTests: XCTestCase {
    func testImportSpineAndResumeAfterRelaunch() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try writeBook(to: directory)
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

    func testListeningNavigationStopsWithinTheChapterAndSavesThePosition() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)
        let session = try await store.importBook(from: writeBook(to: directory))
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try writeBook(to: directory)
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

    func testReviewFindsAnExactExampleInAnImportedBook() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        _ = try await store.importBook(from: writeBook(to: directory))
        try await store.saveWordCard(WordCard(meaning: "night", status: .learning), for: "noc")
        let choices = try await store.reviewCards(for: "noc")
        let details = try await store.reviewDetails(for: XCTUnwrap(choices.first))
        XCTAssertEqual(details.example, VocabularySource(bookTitle: "Podróż", sentence: "Nadchodzi noc."))

        try await store.saveWordCard(WordCard(meaning: "a custom gloss", status: .learning), for: "nad")
        let partial = try await store.reviewCards(for: "nad")
        let partialDetails = try await store.reviewDetails(for: XCTUnwrap(partial.first))
        XCTAssertNil(partialDetails.example)
    }

    func testInvalidEPUBDoesNotAddABook() async throws {
        let directory = try makeDirectory()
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try writeBook(to: directory, addNavigation: true)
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

    func testWordCardsKeepInflectionsSeparateAndSurviveRelaunch() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "„Pies i psa” — biało-czerwony."
        XCTAssertEqual(WordForms.ranges(in: text).map { String(text[$0]) }, ["Pies", "i", "psa", "biało-czerwony"])
        let store = LibraryStore(directory: directory)
        let saved = WordCard(meaning: "dog", status: .learned)
        try await store.saveWordCard(saved, for: "Pies")
        try await store.saveWordCard(WordCard(status: .learning), for: "Koty")
        let reopened = LibraryStore(directory: directory)
        let same = try await reopened.wordCard(for: "pies")
        let different = try await reopened.wordCard(for: "psa")
        XCTAssertEqual(same, saved)
        XCTAssertEqual(different, WordCard())
        let newlyKnown = try await reopened.saveWordCard(WordCard(status: .learned), for: "koty")
        let persisted = try await LibraryStore(directory: directory).wordCard(for: "Koty")
        XCTAssertEqual(newlyKnown.status, .learned)
        XCTAssertEqual(newlyKnown.wasLearning, true)
        XCTAssertEqual(persisted, newlyKnown)
    }

    func testLegacyStatusesAndEncounteredForms() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"początek":{"meaning":"beginning","status":"known"},"gęślą":{"meaning":"instrument","status":"unknown"}}"#.utf8)
            .write(to: directory.appendingPathComponent("word-cards.json"))
        let source = try writeBook(to: directory)
        let store = LibraryStore(directory: directory)
        _ = try await store.importBook(from: source)
        let legacyKnown = try await store.wordCard(for: "Początek")
        let legacyUnknown = try await store.wordCard(for: "gęślą")
        let unseen = try await store.wordCard(for: "zażółć")
        XCTAssertEqual(legacyKnown, WordCard(meaning: "beginning", status: .learned))
        XCTAssertEqual(legacyUnknown, WordCard(meaning: "instrument", status: .encountered))
        XCTAssertEqual(unseen.status, .unencountered)

        _ = try await store.move(to: ReadingPosition(sentence: 2), passing: 0..<2)
        let reopened = LibraryStore(directory: directory)
        let seen = try await reopened.wordCard(for: "Zażółć")
        let notPassed = try await reopened.wordCard(for: "Potem")
        XCTAssertEqual(seen.status, .encountered)
        XCTAssertEqual(notPassed.status, .unencountered)
        try await reopened.saveWordCard(WordCard(status: .ignored), for: "zażółć")
        let ignored = try await reopened.wordCard(for: "Zażółć")
        XCTAssertEqual(ignored.status, .ignored)
    }

    func testOfflineDictionaryFindsInflectedForms() {
        let meanings = PolishDictionary.meanings(for: "psa")
        XCTAssertTrue(meanings.contains { $0.headword == "pies" && $0.gloss.localizedCaseInsensitiveContains("dog") })
        XCTAssertTrue(PolishDictionary.meanings(for: "przełożył").contains { $0.gloss.contains("to translate") })
    }

    func testSavedVocabularyKeepsFormsAndFirstLearningPassageAfterRelaunch() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let first = VocabularySource(bookTitle: "Podróż", sentence: "Nie widziałem psa.")
        let later = VocabularySource(bookTitle: "Inna książka", sentence: "Poszukaj psa.")
        try await store.saveWordCard(WordCard(status: .learning), for: "Psa", source: first)
        try await store.saveWordCard(WordCard(status: .learning), for: "psa", source: later)
        try await store.saveWordCard(WordCard(status: .ignored), for: "pies", source: later)
        let edited = try await store.saveVocabularyEntry(WordCard(meaning: "dog", status: .learned), for: "psa")
        XCTAssertEqual(edited.source, first)

        let reopened = LibraryStore(directory: directory)
        let entries = try await reopened.savedVocabulary()
        XCTAssertEqual(entries.map(\.id), ["pies", "psa"])
        XCTAssertEqual(entries.first?.card.status, .ignored)
        XCTAssertNil(entries.first?.source)
        XCTAssertEqual(entries.last, edited)
        XCTAssertEqual(edited.knownOrigin, .learnedThroughStudy)
    }

    func testVocabularyRecordsFirstKnownOriginAndReadsOlderHistory() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"""
            {
                "żółć":{"meaning":"","status":"learned","milestones":{"known":0},"uneditedLingQImport":true},
                "kot":{"meaning":"","status":"learned","wasLearning":true,"milestones":{"added":20260101,"learned":20260102,"known":20260102}},
                "pies":{"meaning":"","status":"learned","wasLearning":true,"milestones":{"added":20260103,"learned":20260104,"known":20260102}}
            }
            """#.utf8).write(to: directory.appendingPathComponent("word-cards.json"))
        let store = LibraryStore(directory: directory)
        try await store.saveWordCard(WordCard(meaning: "home"), for: "dom")
        let recognized = try await store.saveVocabularyEntry(WordCard(meaning: "home", status: .learned), for: "dom")
        XCTAssertEqual(recognized.knownOrigin, .alreadyKnown)
        let recognitionStats = try await store.statistics(for: .day, containing: .now)
        XCTAssertEqual(recognitionStats.totals.wordsLearned, 0)
        try await store.saveWordCard(WordCard(status: .learning), for: "dom")
        try await store.saveWordCard(WordCard(status: .learned), for: "dom")

        let entries = try await LibraryStore(directory: directory).savedVocabulary()
        let bySpelling = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        XCTAssertEqual(bySpelling["dom"]?.knownOrigin, .alreadyKnown)
        XCTAssertEqual(bySpelling["kot"]?.knownOrigin, .learnedThroughStudy)
        XCTAssertEqual(bySpelling["pies"]?.knownOrigin, .alreadyKnown)
        XCTAssertEqual(bySpelling["żółć"]?.knownOrigin, .unrecorded)
    }

    func testRelatedVocabularyIncludesSavedDictionaryAndSGJPForms() {
        let meanings = PolishDictionary.meanings(for: "troll")
        let related = PolishDictionary.relatedSpellings(for: meanings, among: ["trollów", "pies"])
        let noun = meanings.first { $0.headword == "troll" && $0.partOfSpeech == "noun" }
        XCTAssertEqual(noun.flatMap { related[$0.id] }, ["trollów"])
    }

    func testSGJPFallbackFindsInflectionsAndKeepsIncompleteAnalysesOutOfInlineGlosses() {
        let lookup = PolishDictionary.meanings(forSpellings: ["trollów", "większe", "sol"])
        let trolls = ReadingVocabulary(card: WordCard(), meanings: lookup["trollów"] ?? [])
        XCTAssertEqual(trolls.meanings.map(\.headword), ["troll"])
        XCTAssertEqual(trolls.wordGloss(for: "trollów"), "troll")

        let bigger = ReadingVocabulary(card: WordCard(), meanings: lookup["większe"] ?? [])
        XCTAssertEqual(Set(bigger.meanings.map(\.headword)), ["duży", "wielki"])
        XCTAssertNil(bigger.wordGloss(for: "większe"))

        var sol = ReadingVocabulary(card: WordCard(), meanings: lookup["sol"] ?? [])
        XCTAssertEqual(sol.meanings.map(\.headword), ["solo"])
        XCTAssertNil(sol.wordGloss(for: "sol"))
        sol.card.meaning = "Martian day"
        XCTAssertEqual(sol.wordGloss(for: "sol"), "Martian day")
    }

    func testHoldGlossUsesSavedMeaningAndSkipsAmbiguousOrKnownWords() {
        let lookup = PolishDictionary.meanings(forSpellings: ["psa", "piec", "no-match-xyz"])
        let dog = lookup["psa"] ?? []
        let ambiguous = lookup["piec"] ?? []
        XCTAssertGreaterThan(ambiguous.count, 1)
        XCTAssertEqual(lookup["no-match-xyz"], [])
        XCTAssertEqual(ReadingVocabulary(card: WordCard(), meanings: dog).wordGloss(for: "psa"), "dog")
        XCTAssertNil(ReadingVocabulary(card: WordCard(), meanings: ambiguous).wordGloss(for: "piec"))
        XCTAssertEqual(ReadingVocabulary(card: WordCard(meaning: " a  dog "), meanings: dog).wordGloss(for: "psa"), "a dog")
        for state in [WordCard.Status.learned, .ignored] {
            XCTAssertNil(ReadingVocabulary(card: WordCard(meaning: "dog", status: state), meanings: dog).wordGloss(for: "psa"))
        }
    }

    func testHoldGlossMergesMatchingEntriesAndFindsMissingParticiples() {
        let forms: Set<String> = ["nucił", "wepchnąć", "wrzeszczącego", "krzyczącego", "wyrwała", "uczyła", "twoim"]
        let lookup = PolishDictionary.meanings(forSpellings: forms)
        func gloss(_ form: String, reflexive: Bool = false) -> String? {
            ReadingVocabulary(card: WordCard(), meanings: lookup[form] ?? [])
                .wordGloss(for: form, hasAdjacentReflexivePronoun: reflexive)
        }

        XCTAssertEqual(gloss("nucił"), "hum")
        XCTAssertEqual(lookup["wepchnąć"]?.count, 3)
        XCTAssertEqual(gloss("wepchnąć"), "push in")
        XCTAssertEqual(lookup["wrzeszczącego"]?.map(\.headword), ["wrzeszczeć"])
        XCTAssertEqual(gloss("wrzeszczącego"), "bawl")
        XCTAssertTrue(lookup["krzyczącego"]?.contains { $0.headword == "krzyczeć" } == true)
        XCTAssertEqual(gloss("krzyczącego"), "shout")
        XCTAssertEqual(gloss("wyrwała", reflexive: true), "get away")
        XCTAssertEqual(gloss("wyrwała"), "pull out")
        XCTAssertEqual(gloss("uczyła", reflexive: true), "learn")
        XCTAssertEqual(gloss("uczyła"), "teach")
        XCTAssertEqual(gloss("twoim"), "your")
    }

    func testSuppliedEPUBs() async throws {
        guard let path = ProcessInfo.processInfo.environment["JLANG_TEST_EPUBS"] else {
            throw XCTSkip("Set JLANG_TEST_EPUBS to validate local EPUBs.")
        }
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let roots = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path, isDirectory: true),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension.lowercased() == "epub" }
        XCTAssertFalse(roots.isEmpty)
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        for root in roots {
            let session = try await store.importBook(from: root)
            XCTAssertGreaterThan(session.book.sentenceCount, 100)
            XCTAssertTrue(session.book.chapters.allSatisfy { !$0.sentences.isEmpty })
            XCTAssertFalse(session.entry.title.isEmpty)
            let chapterIndex = session.book.chapters.count / 2
            let chapter = session.book.chapters[chapterIndex]
            let target = ReadingPosition(chapter: chapterIndex, sentence: chapter.sentences.count / 2)
            _ = try await store.move(to: target)
            let restarted = LibraryStore(directory: directory.appendingPathComponent("library"))
            let restored = try await restarted.resume()
            XCTAssertEqual(restored?.entry.position, target)
            XCTAssertEqual(restored?.book.chapters[target.chapter].sentences[target.sentence], chapter.sentences[target.sentence])
        }
        let books = try await store.books()
        XCTAssertEqual(books.count, roots.count)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func writeBook(to directory: URL, addNavigation: Bool = false, firstHeading: String = "Początek") throws -> URL {
        let url = directory.appendingPathComponent("sample.epub")
        let archive = try Archive(url: url, accessMode: .create)
        var files = [
            "META-INF/container.xml": """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="OPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>
                """,
            "OPS/content.opf": """
                <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
                  <metadata><dc:title>Podróż</dc:title><dc:creator>Autor</dc:creator></metadata>
                  <manifest>
                    <item id="chapter2" href="text/second.xhtml" media-type="application/xhtml+xml"/>
                    <item id="chapter1" href="text/pierwszy%20rozdzial.xhtml" media-type="application/xhtml+xml"/>
                    <item id="cover" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>
                  </manifest>
                  <spine><itemref idref="chapter1"/><itemref idref="chapter2"/></spine>
                </package>
                """,
            "OPS/text/pierwszy rozdzial.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <head><title>Ignore this text</title></head>
                  <body><h1>\(firstHeading)</h1>
                    <p>Zażółć&nbsp;<em>gęślą</em> jaźń. Potem odpocznij!</p>
                    <p id="second">To koniec.</p>
                  </body>
                </html>
                """,
            "OPS/text/second.xhtml": """
                <html xmlns="http://www.w3.org/1999/xhtml">
                  <body><p>Nadchodzi noc. Wracamy.</p></body>
                </html>
                """,
            "OPS/cover.jpg": "cover bytes"
        ]
        if addNavigation {
            files["OPS/content.opf"] = files["OPS/content.opf"]?
                .replacingOccurrences(of: "</manifest>", with: """
                    <item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                    </manifest>
                    """)
                .replacingOccurrences(of: "<spine>", with: #"<spine toc="toc">"#)
            files["OPS/toc.ncx"] = """
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
                  <navPoint><navLabel><text>Rozdział pierwszy</text></navLabel><content src="text/pierwszy%20rozdzial.xhtml"/></navPoint>
                  <navPoint><navLabel><text>Rozdział drugi</text></navLabel><content src="text/pierwszy%20rozdzial.xhtml#second"/></navPoint>
                </navMap></ncx>
                """
        }

        for (name, contents) in files {
            let data = Data(contents.utf8)
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        return url
    }
}

extension ReaderTests {
    func testReadingTimeRemainingUsesWordsFromCurrentSentenceThroughEndOfBook() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        let session = try await store.importBook(from: writeBook(to: directory))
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try writeBook(to: directory)
        let calendar = studyCalendar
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

    func testBookVocabularyCoverageCountsOccurrencesAndRefreshesPersistedResults() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        let source = try writeBook(to: directory, firstHeading: "Początek początek początkiem")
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

    func testVocabularyFrequenciesCombineNewEncountersAndExistingBooks() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(#"{"entries":[],"encounteredForms":["psa"]}"#.utf8)
            .write(to: library.appendingPathComponent("library.json"))
        let secondDirectory = directory.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: false)
        let source = try writeBook(to: directory)
        let second = try writeBook(to: secondDirectory, addNavigation: true)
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

    func testVocabularyActivityTracksFirstMilestonesAndCurrentStatus() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"pies":{"meaning":"dog","status":"known"},"kot":{"meaning":"cat","status":"learning"}}"#.utf8)
            .write(to: directory.appendingPathComponent("word-cards.json"))
        let calendar = studyCalendar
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = studyCalendar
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

    private var studyCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        return calendar
    }
}

extension ReaderTests {
    func testLingQPreviewAndMergePreserveLocalVocabularyAndExcludeImportedActivity() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let csv = directory.appendingPathComponent("vocabulary.csv")
        let csvText = "\u{FEFF}term,phrase,meaninglanguage1,meaning1,meaninglanguage2,meaning2\r\n"
            + "Pies,context,en,\"a dog, especially a pet\",en,\"a \"\"dog\"\"\u{000A}on a leash\"\r\n"
            + "psa,context,en,dog,,\r\n"
            + "tak  jest,context,en,that's right,,\r\n"
        try Data(csvText.utf8).write(to: csv)

        let known = directory.appendingPathComponent("known.json")
        try Data(#"[{"word":"PIES","language":"pl"},{"word":"ŻÓŁĆ","language":"pl"},{"word":"chien","language":"fr"}]"#.utf8)
            .write(to: known)
        let cards = directory.appendingPathComponent("cards.json")
        try Data(#"{"count":2,"results":[{"pk":7,"term":"żółty","status":3,"extended_status":null,"hints":[{"locale":"en","text":"yellow"}]}]}"#.utf8)
            .write(to: cards)
        let source = try LingQImport.read(from: [csv, known, cards])
        XCTAssertTrue(source.hasPartialCards)
        XCTAssertEqual(source.skippedRecords, 1)
        XCTAssertEqual(source.entries.count, 5)
        XCTAssertEqual(source.entries.first { $0.id == "pies" }?.meanings, ["a dog, especially a pet", "a \"dog\"\non a leash"])

        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)
        _ = try await store.saveWordCard(WordCard(meaning: "my note", status: .learning), for: "PIES")
        let preview = try await store.previewLingQ(source)
        XCTAssertEqual(preview.new, 4)
        XCTAssertEqual(preview.unchanged, 1)
        let before = try await store.wordCard(for: "żółć")
        XCTAssertEqual(before.status, .unencountered)
        let imported = try await store.importLingQ(source)
        XCTAssertEqual(imported, preview)

        let reopened = LibraryStore(directory: library)
        let preserved = try await reopened.wordCard(for: "pies")
        let learned = try await reopened.wordCard(for: "żółty")
        let importedKnown = try await reopened.wordCard(for: "żółć")
        XCTAssertEqual(preserved.meaning, "my note")
        XCTAssertEqual(preserved.status, .learning)
        XCTAssertEqual(learned.status, .learned)
        XCTAssertEqual(learned.wasLearning, true)
        XCTAssertEqual(importedKnown, WordCard(status: .learned))
        let vocabulary = try await reopened.savedVocabulary()
        XCTAssertEqual(vocabulary.first { $0.id == "żółć" }?.knownOrigin, .unrecorded)
        let phrases = try await reopened.importedPhrases()
        XCTAssertEqual(phrases.map(\.id), ["tak jest"])
        XCTAssertEqual(phrases.first?.card.meaning, "that's right")

        let stats = try await reopened.statistics(for: .allTime, containing: .now)
        XCTAssertEqual(stats.knownWords, 2)
        XCTAssertEqual(stats.learningWords, 2)
        XCTAssertEqual(stats.totals.newKnownWords, 0)
        XCTAssertEqual(stats.totals.wordsAdded, 1) // The local edit predates this import.
        let repeated = try await reopened.importLingQ(source)
        XCTAssertEqual(repeated.unchanged, 5)
        XCTAssertEqual(repeated.new + repeated.updated, 0)
    }

    func testLingQRejectsBrokenCSVAndCanUpgradeAnEarlierUneditedImport() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let csv = directory.appendingPathComponent("vocabulary.csv")
        try Data("term,meaning1\nżaba,\"unfinished".utf8).write(to: csv)
        XCTAssertThrowsError(try LingQImport.read(from: [csv]))
        try Data("term,meaning1\nżaba,frog".utf8).write(to: csv)
        let known = directory.appendingPathComponent("known.json")
        try Data(#"[{"word":"ŻABA","language":"pl"}]"#.utf8).write(to: known)
        let store = LibraryStore(directory: directory.appendingPathComponent("library"))
        _ = try await store.importLingQ(LingQImport.read(from: [csv]))
        let result = try await store.importLingQ(LingQImport.read(from: [known]))
        XCTAssertEqual(result.updated, 1)
        let card = try await store.wordCard(for: "żaba")
        XCTAssertEqual(card.status, .learned)
        XCTAssertEqual(card.meaning, "frog")
    }

    func testLingQLevelsCorrectEarlierImportsAndRespectLocalEdits() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cards = directory.appendingPathComponent("cards.json")
        let known = directory.appendingPathComponent("known.json")
        let csv = directory.appendingPathComponent("filtered.csv")
        try Data(#"""
            [
                {"term":"kot","status":0},
                {"term":"pies","status":1,"extended_status":0},
                {"term":"wilk","status":2,"extended_status":0},
                {"term":"ryba","status":3,"extended_status":0},
                {"term":"koń","status":3,"extended_status":3},
                {"term":"ptak","status":3}
            ]
            """#.utf8).write(to: cards)
        try Data(#"[{"word":"kot","language":"pl"},{"word":"ryba","language":"pl"},{"word":"koń","language":"pl"}]"#.utf8)
            .write(to: known)
        try Data("term,meaning1\nżaba,frog".utf8).write(to: csv)
        let library = directory.appendingPathComponent("library")
        let store = LibraryStore(directory: library)
        _ = try await store.importLingQ(LingQImport.read(from: [known]))
        _ = try await store.saveWordCard(WordCard(status: .ignored), for: "pies")
        _ = try await store.importLingQ(LingQImport.read(from: [known, cards]))
        _ = try await store.importLingQ(LingQImport.read(from: [csv], csvStatus: .learned))
        let reopened = LibraryStore(directory: library)
        let repeated = try await reopened.importLingQ(LingQImport.read(from: [known, cards]))
        XCTAssertEqual(repeated.updated, 0)
        let knownOnly = try await reopened.importLingQ(LingQImport.read(from: [known]))
        XCTAssertEqual(knownOnly.updated, 0)
        let entries = try await reopened.savedVocabulary()
        let byForm = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        XCTAssertEqual(byForm["kot"]?.card.status, .learning)
        XCTAssertNil(byForm["kot"]?.knownOrigin)
        XCTAssertEqual(byForm["pies"]?.card.status, .ignored)
        XCTAssertEqual(byForm["wilk"]?.card.status, .learning)
        XCTAssertEqual(byForm["ryba"]?.card.status, .learned)
        XCTAssertEqual(byForm["ryba"]?.knownOrigin, .learnedThroughStudy)
        XCTAssertEqual(byForm["koń"]?.card.status, .learned)
        XCTAssertEqual(byForm["koń"]?.knownOrigin, .alreadyKnown)
        XCTAssertNil(byForm["koń"]?.card.wasLearning)
        XCTAssertEqual(byForm["ptak"]?.knownOrigin, .unrecorded)
        XCTAssertEqual(byForm["żaba"]?.knownOrigin, .learnedThroughStudy)
    }

    func testLingQStreakContinuesWithoutAddingImportedActivityDays() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("study-stats.json")
        try Data(#"{"streakDays":30,"latestStreakDays":30}"#.utf8).write(to: source)
        let imported = try LingQImport.read(from: [source])
        XCTAssertEqual(imported.streakDays, 30)
        let calendar = studyCalendar
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let afterTomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: day))
        let store = LibraryStore(directory: directory, calendar: calendar)

        try await store.transferLingQStreak(days: 30, lastGoalWasToday: false, on: day)
        let carried = try await store.statistics(for: .allTime, containing: day, today: day)
        XCTAssertEqual(carried.currentStreak, 30)
        XCTAssertEqual(carried.activeDays, 0)
        _ = try await store.saveWordCard(WordCard(status: .learning), for: "jutro", on: day)
        try await store.transferLingQStreak(days: 30, lastGoalWasToday: false, on: day)
        let reopened = LibraryStore(directory: directory, calendar: calendar)
        let continued = try await reopened.statistics(for: .week, containing: tomorrow, today: tomorrow)
        XCTAssertEqual(continued.currentStreak, 31)
        XCTAssertEqual(continued.longestStreak, 31)
        let ended = try await reopened.statistics(for: .allTime, containing: afterTomorrow, today: afterTomorrow)
        XCTAssertEqual(ended.currentStreak, 0)
        XCTAssertEqual(ended.activeDays, 1)
    }
}

extension ReaderTests {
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = studyCalendar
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = studyCalendar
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = studyCalendar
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
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let calendar = studyCalendar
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
        let calendar = studyCalendar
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
