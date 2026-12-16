import Foundation
@testable import JlangReader
import XCTest

final class LingQImportTests: XCTestCase {
    func testLingQPreviewAndMergePreserveLocalVocabularyAndExcludeImportedActivity() async throws {
        let directory = try TestFixtures.makeDirectory()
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
        XCTAssertEqual(stats.totals.wordsAdded, 1)
        let repeated = try await reopened.importLingQ(source)
        XCTAssertEqual(repeated.unchanged, 5)
        XCTAssertEqual(repeated.new + repeated.updated, 0)
    }

    func testLingQRejectsBrokenCSVAndCanUpgradeAnEarlierUneditedImport() async throws {
        let directory = try TestFixtures.makeDirectory()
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
        let directory = try TestFixtures.makeDirectory()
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
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("study-stats.json")
        try Data(#"{"streakDays":30,"latestStreakDays":30}"#.utf8).write(to: source)
        let imported = try LingQImport.read(from: [source])
        XCTAssertEqual(imported.streakDays, 30)
        let calendar = TestFixtures.studyCalendar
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

    func testLingQEdgeCasesConflictingStreaksTXTDetectionAndMultiPageCards() throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let statsA = directory.appendingPathComponent("statsA.json")
        let statsB = directory.appendingPathComponent("statsB.json")
        try Data(#"{"streakDays":10}"#.utf8).write(to: statsA)
        try Data(#"{"streakDays":20}"#.utf8).write(to: statsB)
        XCTAssertThrowsError(try LingQImport.read(from: [statsA, statsB])) { error in
            guard case LingQImport.ImportError.conflictingStreaks = error else {
                return XCTFail("Expected conflictingStreaks, got \(error)")
            }
        }

        let invalidStats = directory.appendingPathComponent("bad.json")
        try Data(#"{"streakDays":99999}"#.utf8).write(to: invalidStats)
        XCTAssertThrowsError(try LingQImport.read(from: [invalidStats]))

        // .txt CSV auto-detection + English meaning preference over non-English
        let txtCSV = directory.appendingPathComponent("export.txt")
        try Data("\u{FEFF}term,meaninglanguage1,meaning1,meaninglanguage2,meaning2\nlas,de,Wald,en,forest\n".utf8)
            .write(to: txtCSV)
        let txtImport = try LingQImport.read(from: [txtCSV])
        XCTAssertEqual(txtImport.entries.first?.id, "las")
        XCTAssertEqual(txtImport.entries.first?.meanings, ["forest", "Wald"])

        // Multi-page cards resolution clears hasPartialCards once all pages are selected.
        let page1 = directory.appendingPathComponent("p1.json")
        let page2 = directory.appendingPathComponent("p2.json")
        try Data(#"{"count":2,"results":[{"pk":1,"term":"las","status":1,"hints":[{"locale":"fr","text":"forêt"},{"locale":"en","text":"forest"}]}]}"#.utf8).write(to: page1)
        try Data(#"{"count":2,"results":[{"pk":2,"term":"dom","status":3,"extended_status":3,"hints":[]}]}"#.utf8).write(to: page2)
        let complete = try LingQImport.read(from: [page1, page2])
        XCTAssertFalse(complete.hasPartialCards)
        XCTAssertEqual(complete.entries.first { $0.id == "las" }?.meanings, ["forest", "forêt"])
    }
}
