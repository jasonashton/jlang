import Foundation
@testable import JlangReader
import XCTest

final class VocabularyTests: XCTestCase {
    func testWordCardsKeepInflectionsSeparateAndSurviveRelaunch() async throws {
        let directory = try TestFixtures.makeDirectory()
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
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"początek":{"meaning":"beginning","status":"known"},"gęślą":{"meaning":"instrument","status":"unknown"}}"#.utf8)
            .write(to: directory.appendingPathComponent("word-cards.json"))
        let source = try TestFixtures.writeBook(to: directory)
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

    func testOfflineDictionaryFindsInflectedFormsAndBuildsEncodedWiktionaryURL() {
        let meanings = PolishDictionary.meanings(for: "psa")
        XCTAssertTrue(meanings.contains { $0.headword == "pies" && $0.gloss.localizedCaseInsensitiveContains("dog") })
        XCTAssertTrue(PolishDictionary.meanings(for: "przełożył").contains { $0.gloss.contains("to translate") })

        let polishDiacritic = PolishDictionary.meanings(for: "żółć")
        let url = polishDiacritic.first?.wiktionaryURL
        XCTAssertNotNil(url)
        XCTAssertEqual(url?.host, "en.wiktionary.org")
        XCTAssertEqual(url?.fragment, "Polish")
        XCTAssertTrue(url?.absoluteString.contains("%C5%BC") == true)
    }

    func testSavedVocabularyKeepsFormsAndFirstLearningPassageAfterRelaunch() async throws {
        let directory = try TestFixtures.makeDirectory()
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
        let directory = try TestFixtures.makeDirectory()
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
}
