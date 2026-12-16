import Foundation
@testable import JlangReader
import XCTest
import ZIPFoundation

final class BackupTests: XCTestCase {
    @MainActor
    func testDamagedOutgoingJournalAllowsRestoreAndRollback() async throws {
        let root = try TestFixtures.makeDirectory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let initial = try Installation(root: root)
        let recorder = LearningRecorder(directory: initial.directory, defaults: defaults, build: "test")
        let archive = root.appending(path: "valid.zip")
        _ = try await BackupArchive.create(store: LibraryStore(directory: initial.directory),
                                           recorder: recorder, settings: [:], at: archive)
        let prepared = try await BackupArchive.prepare(from: archive)
        defer { prepared.discard() }

        func damageAndFlush(_ state: Installation, recorder: LearningRecorder) async throws {
            let file = state.directory.appending(path: "telemetry/events.sqlite")
            try Data("damaged database".utf8).write(to: file, options: .atomic)
            recorder.record(.departure(reason: "restore"))
            await recorder.flush()
            XCTAssertEqual(recorder.dropped, 1)
            do {
                _ = try await recorder.statistics()
                XCTFail("Expected the outgoing journal to be unreadable")
            } catch {}
        }

        try await damageAndFlush(initial, recorder: recorder)
        let restored = try initial.install(prepared, saving: [:])
        XCTAssertEqual(try Installation(root: root).directory, restored.directory)
        let next = LearningRecorder(directory: restored.directory, defaults: defaults, build: "test")
        try await damageAndFlush(restored, recorder: next)
        let previous = try restored.undo(saving: [:])
        XCTAssertEqual(previous.directory, initial.directory)
        XCTAssertEqual(try Installation(root: root).directory, initial.directory)
    }

    @MainActor
    func testRoundTripResumeHistoryReviewAndRollback() async throws {
        let root = try TestFixtures.makeDirectory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let initial = try Installation(root: root)
        let store = LibraryStore(directory: initial.directory)
        let book = try await store.importBook(from: TestFixtures.writeBook(to: root))
        let position = ReadingPosition(chapter: 0, sentence: 1)
        _ = try await store.move(to: position, passing: 0..<1)
        _ = try await store.enableActiveStudy()
        try await store.setStudyGoal(.thirty)
        try await store.saveWordCard(WordCard(meaning: "dog", status: .learning), for: "psa")
        let cards = try await store.reviewCards(for: "psa")
        let due = try await store.gradeReview(XCTUnwrap(cards.first), .recalled, id: UUID())
        let recorder = LearningRecorder(directory: initial.directory, defaults: defaults, build: "test")
        recorder.record(.reveal, visit: UUID())
        let archive = root.appending(path: "sample.zip")
        let summary = try await BackupArchive.create(store: store, recorder: recorder, settings: ["readingMode": "Page"], at: archive)
        XCTAssertEqual(summary, BackupSummary(books: 1, cards: 1, reviews: 1, events: 1, currentTitle: book.entry.title, sentence: 2))
        let zip = try Archive(url: archive, accessMode: .read)
        XCTAssertNotNil(zip["Telemetry/events.jsonl"])
        XCTAssertNil(zip["telemetry/events.sqlite"])
        #if os(macOS)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Scripts/summarize_learning.py")
        let analysis = Process()
        analysis.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        analysis.arguments = ["python3", script.path, archive.path]
        analysis.standardOutput = FileHandle.nullDevice
        try analysis.run()
        analysis.waitUntilExit()
        XCTAssertEqual(analysis.terminationStatus, 0)
        #endif
        let prepared = try await BackupArchive.prepare(from: archive)
        try await store.closeBook()
        let restored = try initial.install(prepared, saving: ["readingMode": "Sentence"])
        let relaunched = try Installation(root: root)
        XCTAssertEqual(restored.directory, relaunched.directory)
        XCTAssertEqual(relaunched.preferences["readingMode"], "Page")
        let next = LibraryStore(directory: relaunched.directory)
        let resumed = try await next.resume()
        XCTAssertEqual(resumed?.entry.position, position)
        XCTAssertEqual(resumed?.book, book.book)
        let stats = try await next.statistics(for: .allTime, containing: .now)
        XCTAssertEqual(stats.goal, .thirty)
        XCTAssertEqual(stats.totals.sentencesRead, 1)
        let restoredCards = try await next.reviewCards(for: "psa")
        XCTAssertEqual(restoredCards.first, due)
        let journal = try await LearningJournal(directory: restored.directory).statistics()
        XCTAssertEqual(journal.count, 1)
        let previous = try relaunched.undo(saving: [:])
        XCTAssertEqual(previous.directory, initial.directory)
        XCTAssertEqual(previous.preferences["readingMode"], "Sentence")
        let original = try await LibraryStore(directory: previous.directory).resume()
        XCTAssertNil(original)
    }

    @MainActor
    func testEmptyLibraryAndChecksumFailure() async throws {
        let root = try TestFixtures.makeDirectory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let state = try Installation(root: root)
        let store = LibraryStore(directory: state.directory)
        let recorder = LearningRecorder(directory: state.directory, defaults: defaults, build: "test")
        let url = root.appending(path: "empty.zip")
        let empty = try await BackupArchive.create(store: store, recorder: recorder, settings: [:], at: url)
        XCTAssertEqual(empty.books, 0)
        XCTAssertEqual(empty.events, 0)
        let zip = try Archive(url: url, accessMode: .update)
        try zip.remove(XCTUnwrap(zip["preferences.json"]))
        let changed = root.appending(path: "changed")
        try Data(#"{"readingMode":"Page"}"#.utf8).write(to: changed)
        try zip.addEntry(with: "preferences.json", fileURL: changed)
        do {
            let backup = try await BackupArchive.prepare(from: url)
            backup.discard()
            XCTFail("Accepted a changed payload")
        } catch BackupError.incomplete {}
        XCTAssertEqual(try Installation(root: root).directory, state.directory)
    }

    func testLargeJournalRollsBackOnLateDuplicateAndCanRetry() async throws {
        let root = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "events.jsonl")
        let journal = LearningJournal(directory: root)
        let session = UUID()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var payload = Data()
        for index in 1...1500 {
            let event = LearningEvent(session: session, sequence: index, date: .now, elapsed: Double(index),
                                      build: "test", cutoff: .midnight, visit: nil, action: .reveal)
            payload.append(try encoder.encode(event))
            payload.append(10)
        }
        let first = try XCTUnwrap(payload.firstIndex(of: 10))
        try (payload + payload[...first]).write(to: file)
        do {
            _ = try await journal.restore(from: file)
            XCTFail("Accepted duplicate after multiple chunks")
        } catch BackupError.invalid {}
        let afterFailure = try await journal.statistics()
        XCTAssertEqual(afterFailure.count, 0)
        try payload.write(to: file)
        let restored = try await journal.restore(from: file)
        XCTAssertEqual(restored, 1500)
        let exported = try await journal.export(to: file)
        XCTAssertEqual(exported, 1500)
    }

    func testBrokenJournalIsRejected() async throws {
        let root = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "events.jsonl")
        let event = LearningEvent(session: UUID(), sequence: 1, date: .now, elapsed: 1,
                                  build: "test", cutoff: .midnight, visit: nil, action: .reveal)
        let line = try JSONEncoder().encode(event) + Data([10])
        for bytes in [line + line, Data(line.dropLast())] {
            try bytes.write(to: file)
            let journal = LearningJournal(directory: root.appending(path: UUID().uuidString))
            do {
                _ = try await journal.restore(from: file)
                XCTFail("Accepted duplicate IDs or incomplete record")
            } catch BackupError.invalid {}
        }
    }

    func testUnexpectedAndRepeatedPathsNeverActivate() async throws {
        let root = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "sample")
        try Data("text".utf8).write(to: source)
        for paths in [["../escape"], ["library.json", "library.json"], ["App/APIKey"], ["preferences.json"]] {
            let url = root.appending(path: UUID().uuidString)
            let zip = try Archive(url: url, accessMode: .create)
            for path in paths { try zip.addEntry(with: path, fileURL: source) }
            do {
                let result = try await BackupArchive.prepare(from: url)
                result.discard()
                XCTFail("Accepted malformed archive")
            } catch {}
            XCTAssertFalse(try Installation(root: root).canUndo)
        }
    }
}

extension BackupTests {
    @MainActor
    func testMissingStoresAndAssets() async throws {
        let root = try TestFixtures.makeDirectory()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let initial = try Installation(root: root)
        let store = LibraryStore(directory: initial.directory)
        let book = try await store.importBook(from: TestFixtures.writeBook(to: root))
        let recorder = LearningRecorder(directory: initial.directory, defaults: defaults, build: "test")
        let url = root.appending(path: "original.zip")
        _ = try await BackupArchive.create(store: store, recorder: recorder, settings: [:], at: url)
        for path in ["library.json", book.entry.id + "/original.epub", book.entry.id + "/cover", book.entry.id + "/text.json"] {
            let copy = root.appending(path: UUID().uuidString)
            try FileManager.default.copyItem(at: url, to: copy)
            let zip = try Archive(url: copy, accessMode: .update)
            try zip.remove(XCTUnwrap(zip[path]))
            do {
                let result = try await BackupArchive.prepare(from: copy)
                result.discard()
                XCTFail("Accepted missing \(path)")
            } catch BackupError.incomplete {}
        }
    }

    func testNewSchemasAndUnsafeEntries() async throws {
        let root = try TestFixtures.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "future")
        try Data("{\"version\":2}\n".utf8).write(to: source)
        do {
            _ = try await LearningJournal(directory: root).restore(from: source)
            XCTFail("Accepted future event")
        } catch BackupError.incompatible {}
        let file = root.appending(path: "future.zip")
        try Archive(url: file, accessMode: .create).addEntry(with: "manifest.json", fileURL: source)
        do {
            let result = try await BackupArchive.prepare(from: file)
            result.discard()
            XCTFail("Accepted future manifest")
        } catch BackupError.incompatible {}
        var bytes = try Data(contentsOf: file)
        for (signature, offset) in [([80,75,3,4], 22), ([80,75,1,2], 24)] {
            let index = try XCTUnwrap(bytes.range(of: Data(signature.map(UInt8.init)))).lowerBound + offset
            bytes.replaceSubrange(index..<(index + 4), with: [0,0,128,0])
        }
        try bytes.write(to: file)
        do {
            let result = try await BackupArchive.prepare(from: file)
            result.discard()
            XCTFail("Accepted oversized manifest")
        } catch BackupError.tooLarge {}
        let link = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let linked = root.appending(path: "link.zip")
        let zip = try Archive(url: linked, accessMode: .create)
        try zip.addEntry(with: "manifest.json", fileURL: link)
        XCTAssertEqual(zip["manifest.json"]?.type, .symlink)
        do {
            let result = try await BackupArchive.prepare(from: linked)
            result.discard()
            XCTFail("Accepted symlink")
        } catch BackupError.invalid {}
    }

    func testCrashRecoveryAndRetirement() throws {
        let root = try TestFixtures.makeDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        func candidate() throws -> PreparedBackup {
            let folder = root.appending(path: UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let summary = BackupSummary(books: 0, cards: 0, reviews: 0, events: 0, currentTitle: nil, sentence: nil)
            return PreparedBackup(date: .now, summary: summary, preferences: [:], directory: folder)
        }
        let pending = UUID()
        let orphan = root.appending(path: "jlang-" + pending.uuidString)
        try fm.createDirectory(at: orphan, withIntermediateDirectories: false)
        try JSONEncoder().encode(pending).write(to: root.appending(path: "jlang-pending.json"))
        let initial = try Installation(root: root)
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
        try fm.createDirectory(at: initial.directory, withIntermediateDirectories: false)
        let first = try initial.install(candidate(), saving: [:])
        let second = try first.install(candidate(), saving: ["mode": "saved"])
        XCTAssertFalse(fm.fileExists(atPath: initial.directory.path))
        XCTAssertEqual(try second.undo(saving: [:]).undo(saving: ["mode": "saved"]).directory, second.directory)
        try fm.removeItem(at: second.directory)
        let recovered = try Installation(root: root)
        XCTAssertEqual(recovered.directory, first.directory)
        XCTAssertEqual(recovered.preferences["mode"], "saved")
        XCTAssertFalse(recovered.canUndo)
        XCTAssertEqual(try Installation(root: root).activation, recovered.activation)
        try Data("broken".utf8).write(to: root.appending(path: "jlang-installation.json"))
        XCTAssertThrowsError(try Installation(root: root))
        let repaired = try Installation.recovery(root: root).install(candidate(), saving: [:])
        XCTAssertFalse(repaired.canUndo)
        XCTAssertEqual(try Installation(root: root).directory, repaired.directory)
        XCTAssertTrue(fm.fileExists(atPath: first.directory.path))
    }
}

extension BackupTests {
    func testBackupFolderDisplaysCompletePath() {
        let root = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs")
        XCTAssertEqual(FolderDestination.displayPath(for: root), "iCloud Drive")
        let nested = root.appending(path: "Documents/Polski język/jlang")
        XCTAssertEqual(FolderDestination.displayPath(for: nested), "iCloud Drive / Documents / Polski język / jlang")
        let other = URL(fileURLWithPath: "/provider/Family Documents/jlang")
        XCTAssertEqual(FolderDestination.displayPath(for: other), "/provider/Family Documents/jlang")
    }

    func testFolderPublicationChecksIdentityAndPreservesPreviousBackup() throws {
        let root = try TestFixtures.makeDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let directory = root.appending(path: "selected")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let original = try FolderDestination(in: directory)
        let saved = try JSONEncoder().encode(original)
        let destination = try JSONDecoder().decode(FolderDestination.self, from: saved)
        let archive = root.appending(path: "one.zip")
        let first = Data("first".utf8)
        try first.write(to: archive)
        XCTAssertEqual(try destination.publish(archive, in: directory), first.count)
        try Data("second".utf8).write(to: archive)
        XCTAssertThrowsError(try destination.publish(archive, in: directory))
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "one.zip")), first)
        let names = try fm.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(".partial") })
        let marker = try XCTUnwrap(names.first { $0.hasPrefix("jlang-folder-") })
        try Data("wrong".utf8).write(to: directory.appending(path: marker))
        let other = root.appending(path: "two.zip")
        try first.write(to: other)
        XCTAssertThrowsError(try destination.publish(other, in: directory))
        try fm.moveItem(at: directory, to: root.appending(path: "moved"))
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try destination.publish(other, in: directory))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
}
