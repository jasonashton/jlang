import Foundation
@testable import JlangReader
import XCTest

final class LearningJournalTests: XCTestCase {
    func testReopenRetryOrderingAndCutoff() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = LearningJournal(directory: directory)
        let session = UUID(), visit = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-16T06:00:00Z"))
        let cutoff = try XCTUnwrap(StudyDayEnd(minutesAfterMidnight: 120))
        let actions: [LearningAction] = [
            .presentation(book: "id", chapter: 0, start: 0, end: 1, mode: "Sentence", hidden: false, revision: "v1"),
            .translation(state: "requested"), .translation(state: "visible"), .translation(state: "hidden"),
            .departure(reason: "advance")
        ]
        let events = actions.enumerated().map { i, action in
            LearningEvent(session: session, sequence: i, date: date, elapsed: Double(i), build: "test",
                          cutoff: cutoff, calendar: calendar, visit: visit, action: action)
        }
        try await journal.append(events)
        let reopened = LearningJournal(directory: directory)
        try await reopened.append(events)
        let stats = try await reopened.statistics()
        XCTAssertEqual(stats.count, 5)
        XCTAssertGreaterThan(stats.bytes, 0)
        let file = directory.appending(path: "data.jsonl")
        try await reopened.export(to: file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let read = try Data(contentsOf: file).split(separator: 10).map { try decoder.decode(LearningEvent.self, from: $0) }
        XCTAssertEqual(read.map(\.id), events.map(\.id))
        XCTAssertTrue(read.allSatisfy { $0.visit == visit && $0.studyDay == 20261215 && $0.offsetMinutes == -300 })
        XCTAssertEqual(read.first?.date, date)
    }

    @MainActor
    func testPauseFlushClearAndRestart() async throws {
        let directory = try TestFixtures.makeDirectory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let recorder = LearningRecorder(directory: directory, defaults: defaults, build: "test")
        let originalSalt = recorder.salt
        recorder.record(.reveal)
        recorder.setEnabled(false)
        recorder.record(.answerShown)
        let stats = try await recorder.statistics()
        XCTAssertEqual(stats.count, 2)
        let next = LearningRecorder(directory: directory, defaults: defaults, build: "test")
        XCTAssertFalse(next.enabled)
        XCTAssertEqual(next.salt, originalSalt)
        next.setEnabled(true)
        for _ in 0..<100 { next.record(.reveal) }
        try await next.clear()
        XCTAssertNotEqual(next.salt, originalSalt)
        let cleared = try await next.statistics()
        XCTAssertEqual(cleared.count, 0)
        next.record(.scene(active: true))
        let after = try await next.statistics()
        XCTAssertEqual(after.count, 1)
    }

    func testSustainedReadingBatchesPreserveAllVisits() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = LearningJournal(directory: directory)
        let session = UUID(), salt = UUID()
        let start = Date()
        let tokens = (0..<12).map {
            TokenExposure(key: LearningEvent.key(String($0), salt: salt), status: .learned, encounters: 10, reviews: 0)
        }
        let clock = ContinuousClock()
        let duration = try await clock.measure {
            for i in 0..<360 {
                let visit = UUID()
                let actions: [LearningAction] = [
                    .presentation(book: "fixture", chapter: 0, start: i, end: i + 1, mode: "Sentence",
                                  hidden: false, revision: LearningEvent.key(String(i), salt: salt)),
                    .familiarity(tokens: tokens), .study(seconds: 10), .departure(reason: "advance")
                ]
                try await journal.append(actions.enumerated().map { n, action in
                    let elapsed = Double(10 * i + (n < 2 ? 0 : 10))
                    return LearningEvent(session: session, sequence: i * 4 + n, date: start.addingTimeInterval(elapsed),
                                         elapsed: elapsed, build: "test", cutoff: .midnight, visit: visit, action: action)
                })
            }
        }
        let stats = try await journal.statistics()
        XCTAssertEqual(stats.count, 1440)
        print("Synthetic study hour (360 batches): \(stats.bytes) bytes, \(duration) for capture and persistence")
    }

    func testFamilyAndReviewEvidenceSurvivesExportAndRestore() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.saveWordCard(WordCard(meaning: "private definition", status: .learning), for: "psa")
        let cards = try await store.reviewCards(for: "psa")
        let first = try await store.gradeReview(XCTUnwrap(cards.first), .recalled, id: UUID(), on: date)
        let sentence = "— Pies, nie psa?"
        let tokens = try await store.exposureSnapshot([sentence], salt: UUID())
        let other = try await store.exposureSnapshot([sentence], salt: UUID())
        XCTAssertEqual(tokens.count, 3)
        let families = try XCTUnwrap(tokens[0].families)
        XCTAssertFalse(Set(families).isDisjoint(with: try XCTUnwrap(tokens[2].families)))
        XCTAssertNotEqual(families, other[0].families)
        XCTAssertFalse(try XCTUnwrap(tokens[2].morphologyV1).isEmpty)
        XCTAssertEqual(tokens[2].review?.lastReview, date)
        XCTAssertEqual(tokens[2].review?.lastGrade, .recalled)
        XCTAssertEqual(tokens[2].review?.due, first.due)
        let features = SentenceFeatures(sentence, paragraphStart: true)
        XCTAssertTrue(features.question && features.dialogueDash && features.paragraphStart)
        XCTAssertEqual(features.negations, [1])
        XCTAssertEqual(features.capitals, [0])
        XCTAssertEqual(features.commas, 1)
        let actions: [LearningAction] = [
            .structureV1(sentences: [features]), .familiarity(tokens: tokens),
            .navigation(intent: "search", chapter: 0, sentence: 12),
            .audioPosition(id: UUID(), token: 1, seconds: nil, duration: nil, trigger: "hold"),
            .helpOptions(start: 0, ready: true, indices: [2], sources: ["saved"], highlights: true),
            .translationOption(state: "cached"), .renderedGloss(start: 0, indices: [2], sources: ["saved"]),
            .loss(count: 1)
        ]
        let journal = LearningJournal(directory: directory)
        let file = directory.appending(path: "export.jsonl")
        try await journal.append(actions.enumerated().map { i, action in
            LearningEvent(session: UUID(), sequence: i, date: date, elapsed: 0, build: "test",
                          cutoff: .midnight, visit: nil, action: action)
        })
        try await journal.export(to: file)
        let original = try Data(contentsOf: file)
        for value in ["private definition", #""pies""#, #""psa""#, sentence] {
            XCTAssertFalse(String(decoding: original, as: UTF8.self).contains(value))
        }
        try await journal.clear()
        let count = try await journal.restore(from: file)
        XCTAssertEqual(count, actions.count)
        try await journal.export(to: file)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testGlossProvenanceFollowsActualResolution() {
        let text = "psa"
        let ranges = WordForms.ranges(in: text)
        let entries = PolishDictionary.meanings(for: text)
        func source(_ card: WordCard, _ meanings: [DictionaryMeaning]) -> String? {
            ReadingVocabulary(card: card, meanings: meanings)
                .resolvedGloss(in: text, words: ranges, at: 0, alignedGloss: "dog")?.source
        }
        XCTAssertEqual(source(WordCard(), []), "context")
        XCTAssertEqual(source(WordCard(), entries), "dictionary")
        XCTAssertEqual(source(WordCard(meaning: "dog"), entries), "saved")
        XCTAssertNil(source(WordCard(status: .learned), entries))
    }

    func testGrammarCapturesAlternativesAndReadsOlderSnapshots() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let tokens = try await store.exposureSnapshot(["Dał mu rower. Bratu. Qqqxyz."], salt: UUID())
        XCTAssertEqual(tokens.map(\.grammarV1), [["verb"], ["third.dat"], ["noun.acc", "noun.nom"], ["noun.dat"], []])
        let old = Data(#"{"key":"hash","status":"learned","reviews":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(TokenExposure.self, from: old).grammarV1)
    }

    func testSnapshotIsHistoricalAndExportContainsNoText() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let salt = UUID()
        try await store.saveWordCard(WordCard(meaning: "private meaning", status: .learned), for: "rower")
        let tokens = try await store.exposureSnapshot(["Rower oraz rower."], salt: salt)
        try await store.saveWordCard(WordCard(status: .ignored), for: "rower")
        XCTAssertEqual(tokens.map(\.status), [.learned, .unencountered, .learned])
        XCTAssertEqual(tokens.first?.key, tokens.last?.key)
        XCTAssertNotEqual(tokens.first?.key, LearningEvent.key("rower", salt: UUID()))
        let json = String(decoding: try JSONEncoder().encode(LearningAction.familiarity(tokens: tokens)), as: UTF8.self)
        for value in ["rower", "oraz", "private meaning", salt.uuidString] { XCTAssertFalse(json.contains(value)) }
    }

    @MainActor
    func testUnavailableDirectoryCountsDropsWithoutBlockingStudy() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocker = directory.appending(path: "file")
        try Data().write(to: blocker)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = LearningRecorder(directory: blocker, defaults: defaults, build: "test")
        recorder.record(.reveal)
        do {
            _ = try await recorder.statistics()
            XCTFail("Expected an unavailable journal")
        } catch {
            XCTAssertEqual(recorder.dropped, 1)
        try FileManager.default.removeItem(at: blocker)
        recorder.record(.answerShown)
        let export = directory.appending(path: "recovered.jsonl")
        try await recorder.export(to: export)
        let rows = try String(contentsOf: export, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.first?.contains(#""loss":{"count":1}"#) == true)
        }
    }
}

#if os(macOS)
extension LearningJournalTests {
    func testAnalysisOfExportedReadingListeningAndReview() async throws {
        let directory = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID(), play = UUID(), replay = UUID()
        let journal = LearningJournal(directory: directory)
        let token = TokenExposure(key: "sample", status: .learned, encounters: 3, reviews: 1)
        let read = LearningAction.presentation(book: "book", chapter: 0, start: 1, end: 2, mode: "Sentence",
                                              hidden: false, revision: "v1")
        let listen = LearningAction.presentation(book: "book", chapter: 0, start: 2, end: 3, mode: "Listen & Reveal",
                                                hidden: true, revision: "v2")
        let visits: [[LearningAction]] = [
            [read, .familiarity(tokens: [token]), .translation(state: "cached"), .translation(state: "visible"),
             .study(seconds: 2), .departure(reason: "advance")],
            [read, .familiarity(tokens: [token]), .gloss(indices: [0]), .departure(reason: "advance")],
            [listen, .playback(id: play, target: "listening", automatic: true, provider: "Apple", voice: nil, speed: "Normal"),
             .audio(id: play, state: "completed"),
             .playback(id: replay, target: "listening", automatic: false, provider: "Apple", voice: nil, speed: "Normal"),
             .audio(id: replay, state: "started"), .reveal, .audio(id: replay, state: "stopped"), .departure(reason: "advance")],
            [.prompt(key: "sample", due: true), .answerShown, .graded(id: UUID(), grade: .recalled)],
            [read]
        ]
        var events: [LearningEvent] = []
        for actions in visits {
            let visit = UUID()
            for action in actions {
                events.append(LearningEvent(session: session, sequence: events.count, date: .now,
                                            elapsed: Double(events.count), build: "test", cutoff: .midnight,
                                            visit: visit, action: action))
            }
        }
        try await journal.append(events)
        let url = directory.appending(path: "events.jsonl")
        try await journal.export(to: url)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Scripts/summarize_learning.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let counts = try XCTUnwrap(data["counts"] as? [String: Int])
        XCTAssertEqual(counts["known_first"], 1)
        XCTAssertEqual(counts["translated_first"], 1)
        XCTAssertEqual(counts["translated_repeat", default: 0], 0)
        XCTAssertEqual(counts["known_repeat"], 1)
        XCTAssertEqual(counts["incomplete_or_other_exit"], 1)
        XCTAssertEqual(counts["replayed_before_text"], 1)
        XCTAssertEqual(counts["stopped_plays"], 1)
        XCTAssertEqual(counts["recalled"], 1)
        let grades = try XCTUnwrap(data["grades_by_prior_presentations"] as? [String: [String: Int]])
        XCTAssertEqual(grades["1-4"]?["recalled"], 1)
    }
}
#endif
