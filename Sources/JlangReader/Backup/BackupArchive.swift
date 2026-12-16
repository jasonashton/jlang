import CryptoKit
import Foundation
import ZIPFoundation

struct BackupVersion: Decodable { let version: Int }

public enum BackupError: LocalizedError {
    case invalid, incompatible, incomplete, tooLarge, unavailable
    public var errorDescription: String? {
        switch self {
        case .invalid: "This backup is damaged or isn’t a jlang backup."
        case .incompatible: "This backup needs a different version of jlang."
        case .incomplete: "Some required library data is missing. Check the original library or choose another backup."
        case .tooLarge: "This backup exceeds the supported size or file count."
        case .unavailable: "The selected backup is no longer available."
        }
    }
}

public struct BackupSummary: Codable, Equatable, Sendable {
    public let books: Int
    public let cards: Int
    public let reviews: Int
    public let events: Int
    public let currentTitle: String?
    public let sentence: Int?
}

public struct PreparedBackup: Sendable {
    public let date: Date
    public let summary: BackupSummary
    public let preferences: [String: String]
    public let directory: URL

    public func discard() { try? FileManager.default.removeItem(at: directory) }
}

public enum BackupArchive {
    static let stores = ["library.json", "word-cards.json", "study-activity.json", "active-study.json", "vocabulary-reviews.json"]
    static let telemetry = "Telemetry/events.jsonl"
    private static let manifest = "manifest.json"
    private static let preferences = "preferences.json"
    private static let maxBytes: UInt64 = 16 * 1024 * 1024 * 1024
    private static let maxFiles = 30_010
    private static var fm: FileManager { .default }

    private struct Manifest: Codable {
        let version: Int
        let id: UUID
        let created: Date
        let files: [String: Digest]
        let absent: [String]
    }

    private struct Digest: Codable, Equatable {
        var bytes: UInt64
        var sha256: String
    }

    static func validID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validPath(_ path: String) -> Bool {
        if stores.contains(path) || [telemetry, preferences, manifest].contains(path) { return true }
        let components = path.components(separatedBy: "/")
        return components.count == 2 && validID(components[0]) && ["original.epub", "text.json", "cover"].contains(components[1])
    }

    private static func digest(_ url: URL) throws -> Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var sha = SHA256(), bytes: UInt64 = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            sha.update(data: chunk)
            bytes += UInt64(chunk.count)
        }
        return Digest(bytes: bytes, sha256: sha.finalize().map { String(format: "%02x", $0) }.joined())
    }

    // Only the store actor reads live library files. Compression operates on private copies.
    public static func create(store: LibraryStore, recorder: LearningRecorder, settings: [String: String],
                              at url: URL) async throws -> BackupSummary {
        let staging = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: staging.appending(path: "Telemetry"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        // A late grade must never precede its FSRS commit in the backup.
        let events = try await recorder.export(to: staging.appending(path: telemetry))
        let snapshot = try await store.stageBackup(in: staging)
        try JSONEncoder().encode(settings).write(to: staging.appending(path: preferences))
        let temporary = staging.appending(path: "snapshot.zip")
        try write(files: snapshot + [preferences, telemetry], from: staging, to: temporary)
        // Verify the actual ZIP including CRC, hashes and logical stores before publishing.
        let index = try unpack(temporary, into: nil)
        let summary = try validate(staging, index: index, events: events)
        try fm.moveItem(at: temporary, to: url)
        return summary
    }

    private static func write(files: [String], from folder: URL, to url: URL) throws {
        guard files.count < maxFiles else { throw BackupError.tooLarge }
        let zip = try Archive(url: url, accessMode: .create)
        var hashes: [String: Digest] = [:]
        for file in files {
            let info = try digest(folder.appending(path: file))
            if file.hasSuffix("/original.epub"), !file.hasPrefix(info.sha256 + "/") { throw BackupError.invalid }
            hashes[file] = info
            try zip.addEntry(with: file, relativeTo: folder,
                             compressionMethod: file.hasSuffix(".epub") || file.hasSuffix("/cover") ? .none : .deflate)
        }
        let index = Manifest(version: 1, id: UUID(), created: .now, files: hashes, absent: stores.filter { hashes[$0] == nil })
        try JSONEncoder().encode(index).write(to: folder.appending(path: manifest))
        try zip.addEntry(with: manifest, relativeTo: folder)
    }

    private static func unpack(_ url: URL, into folder: URL?) throws -> Manifest {
        var manifestData = Data()
        let zip = try Archive(url: url, accessMode: .read)
        var hashes: [String: Digest] = [:]
        var remaining = maxBytes
        for entry in zip {
            try Task.checkCancellation()
            let name = entry.path
            guard entry.type == .file, validPath(name), hashes[name] == nil else { throw BackupError.invalid }
            guard hashes.count < maxFiles, entry.uncompressedSize <= remaining,
                  name != manifest || entry.uncompressedSize <= 8_000_000,
                  name != preferences || entry.uncompressedSize <= 64_000,
                  !name.hasSuffix(".json") || entry.uncompressedSize <= 512 * 1024 * 1024 else { throw BackupError.tooLarge }
            let output = try folder.map { directory in
                let target = directory.appending(path: name)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard fm.createFile(atPath: target.path, contents: nil) else { throw BackupError.unavailable }
                return try FileHandle(forWritingTo: target)
            }
            defer { try? output?.close() }
            var sha = SHA256()
            var bytes: UInt64 = 0
            let crc = try zip.extract(entry) { chunk in
                bytes += UInt64(chunk.count)
                guard bytes <= entry.uncompressedSize else { throw BackupError.tooLarge }
                try Task.checkCancellation()
                sha.update(data: chunk)
                if name == manifest { manifestData.append(chunk) }
                try output?.write(contentsOf: chunk)
            }
            guard bytes == entry.uncompressedSize, crc == entry.checksum else { throw BackupError.invalid }
            remaining -= bytes
            hashes[name] = Digest(bytes: bytes, sha256: sha.finalize().map { String(format: "%02x", $0) }.joined())
        }
        guard hashes.removeValue(forKey: manifest) != nil else { throw BackupError.invalid }
        guard try JSONDecoder().decode(BackupVersion.self, from: manifestData).version == 1 else { throw BackupError.incompatible }
        let index = try JSONDecoder().decode(Manifest.self, from: manifestData)
        guard index.files == hashes, hashes[telemetry] != nil, hashes[preferences] != nil,
              index.absent.sorted() == stores.filter({ hashes[$0] == nil }).sorted() else { throw BackupError.incomplete }
        return index
    }

    public static func prepare(from archive: URL) async throws -> PreparedBackup {
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let index = try unpack(archive, into: folder)
            let settings = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appending(path: preferences)))
            // 'Telemetry' and 'telemetry' are the same directory on case-insensitive volumes.
            let log = folder.appending(path: "events.jsonl")
            try fm.moveItem(at: folder.appending(path: telemetry), to: log)
            try fm.removeItem(at: folder.appending(path: "Telemetry"))
            let count = try await LearningJournal(directory: folder).restore(from: log)
            for name in [manifest, preferences, "events.jsonl"] { try fm.removeItem(at: folder.appending(path: name)) }
            let summary = try validate(folder, index: index, events: count)
            return PreparedBackup(date: index.created, summary: summary, preferences: settings, directory: folder)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func validate(_ folder: URL, index: Manifest, events: Int) throws -> BackupSummary {
        var catalog = BookCatalogStore(directory: folder)
        let books = try catalog.loadCatalog()
        var ids = Set<String>()
        for item in books.entries {
            guard validID(item.id), ids.insert(item.id).inserted,
                  index.files[item.id + "/original.epub"]?.sha256 == item.id,
                  !item.hasCover || index.files[item.id + "/cover"] != nil else { throw BackupError.incomplete }
            let data = try Data(contentsOf: folder.appending(path: item.id + "/text.json"))
            let book = try JSONDecoder().decode(Book.self, from: data)
            guard book.sentenceCount == item.sentenceCount, book.position(ofOrdinal: item.sentenceNumber) == item.position,
                  book.chapters.allSatisfy({ chapter in
                      !chapter.sentences.isEmpty && chapter.paragraphStarts.first == 0 &&
                      chapter.paragraphStarts.allSatisfy { chapter.sentences.indices.contains($0) } &&
                      chapter.paragraphStarts == chapter.paragraphStarts.sorted()
                  }) else { throw BackupError.invalid }
        }
        for name in index.files.keys where name.contains("/") && name != telemetry {
            guard ids.contains(String(name.prefix(64))) else { throw BackupError.invalid }
        }
        let current = books.entries.first { $0.id == books.openBookID }
        guard books.openBookID == nil || current != nil else { throw BackupError.invalid }
        var vocabulary = VocabularyStore(directory: folder)
        var reviews = VocabularyReviewStore(directory: folder, calendar: .current)
        var study = StudyHistoryStore(directory: folder, calendar: .current)
        let cards = try vocabulary.loadCards()
        let history = try reviews.loadHistory()
        guard history.schemaVersion >= 1, history.parameters == VocabularyReviewHistory().parameters else {
            throw BackupError.incompatible
        }
        for (key, entry) in history.entries {
            guard cards[key] != nil, !entry.events.isEmpty, entry.events.last?.due == entry.state.due,
                  (0...2).contains(entry.state.learningSteps), entry.state.reps >= 0, entry.state.lapses >= 0,
                  entry.state.reps <= 1_000_000_000, entry.state.lapses <= entry.state.reps else {
                throw BackupError.invalid
            }
        }
        let activity = try study.loadActivity()
        let counts = 0...1_000_000_000
        guard activity.wordEncounters?.values.allSatisfy(counts.contains) != false,
              activity.readingActivity?.values.allSatisfy({ day in
                  counts.contains(day.words) && counts.contains(day.sentences) &&
                  counts.contains(day.pace?.words ?? 0) && (0...100_000).contains(day.pace?.seconds ?? 0)
              }) != false else { throw BackupError.invalid }
        if index.files["active-study.json"] != nil {
            let data = try Data(contentsOf: folder.appending(path: "active-study.json"))
            let active = try JSONDecoder().decode(ActiveStudyHistory.self, from: data)
            guard (0..<1440).contains(active.dayEndMinutes ?? 0),
                  active.days.values.allSatisfy({ (0...100_000).contains($0.seconds) }) else { throw BackupError.invalid }
        }
        return BackupSummary(books: ids.count, cards: cards.count, reviews: try reviews.enrolledReviews(cards: cards).count, events: events,
                             currentTitle: current?.title, sentence: current?.sentenceNumber)
    }
}
