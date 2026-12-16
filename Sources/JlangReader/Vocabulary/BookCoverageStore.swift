import CryptoKit
import Foundation

/// Owns cached per-book vocabulary coverage (`book-vocabulary-coverage-v1.json`) and word-frequency indices.
struct BookCoverageStore {
    private struct BookFrequency {
        var occurrences = 0
        var books = 0
    }

    let directory: URL
    private let downloadEPUB: @Sendable (WolneLekturyBook) async throws -> URL
    private var file: JSONFileStore<[String: BookVocabularyCoverage]>
    var inFlight: [String: Task<BookVocabularyCoverage, Error>] = [:]

    init(
        directory: URL,
        downloadEPUB: @escaping @Sendable (WolneLekturyBook) async throws -> URL = { try await WolneLektury.downloadEPUB(for: $0) }
    ) {
        self.directory = directory
        self.downloadEPUB = downloadEPUB
        self.file = JSONFileStore(url: directory.appendingPathComponent("book-vocabulary-coverage-v1.json"))
    }

    mutating func cachedCoverage() -> [String: BookVocabularyCoverage] {
        file.loadBestEffort(default: { [:] })
    }

    mutating func saveCoverage(_ coverage: BookVocabularyCoverage, for key: String) {
        var next = cachedCoverage()
        next[key] = coverage
        file.saveBestEffort(next)
    }

    func freshCachedCoverage(for key: String, force: Bool, on date: Date, cache: [String: BookVocabularyCoverage]) -> BookVocabularyCoverage? {
        guard !force, let cached = cache[key],
              (0..<24 * 60 * 60).contains(date.timeIntervalSince(cached.checkedAt)) else {
            return nil
        }
        return cached
    }

    func makeCoverageTask(
        cards: [String: StoredWordCard], on date: Date,
        frequencies: @escaping @Sendable () async throws -> [String: Int]
    ) -> Task<BookVocabularyCoverage, Error> {
        Task.detached(priority: .utility) {
            var known = 0
            var total = 0
            for (form, occurrences) in try await frequencies() {
                switch cards[form]?.card.status {
                case .ignored: continue
                case .learned: known += occurrences
                default: break
                }
                total += occurrences
            }
            return BookVocabularyCoverage(knownWords: known, totalWords: total, checkedAt: date)
        }
    }

    func wolneLekturyFrequenciesLoader(for book: WolneLekturyBook) -> @Sendable () async throws -> [String: Int] {
        let key = BookVocabularyCoverage.key(for: book)
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = directory.appendingPathComponent("wolne-lektury-word-frequencies", isDirectory: true)
        let index = folder.appendingPathComponent("\(digest)-v1.json")
        let downloader = downloadEPUB
        return {
            if let counts = Self.readWordFrequencies(at: index) { return counts }
            let file = try await downloader(book)
            defer { try? FileManager.default.removeItem(at: file) }
            let parsed = try EPUB.read(from: file, fallbackTitle: book.title).book
            let counts = try Self.wordFrequencies(in: parsed)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.cacheWordFrequencies(counts, at: index)
            return counts
        }
    }

    static func vocabularyFrequencies(
        for spellings: Set<String>, bookFolders: [URL], seen: [String: Int]
    ) async throws -> [String: VocabularyFrequency] {
        guard !spellings.isEmpty else { return [:] }
        let (totals, fictionRates) = try await runDetached(priority: .utility) {
            var totals: [String: BookFrequency] = [:]
            for folder in bookFolders {
                try Task.checkCancellation()
                for (spelling, count) in try Self.wordFrequencies(in: folder) where spellings.contains(spelling) {
                    totals[spelling, default: BookFrequency()].occurrences += count
                    totals[spelling, default: BookFrequency()].books += 1
                }
            }
            return (totals, try PolishFictionFrequency.rates(for: spellings))
        }
        try Task.checkCancellation()
        return Dictionary(uniqueKeysWithValues: spellings.map { spelling in
            (spelling, VocabularyFrequency(seen: seen[spelling, default: 0],
                                          libraryOccurrences: totals[spelling]?.occurrences ?? 0,
                                          books: totals[spelling]?.books ?? 0,
                                          fictionPerMillion: fictionRates[spelling]))
        })
    }

    static func wordFrequencies(in folder: URL) throws -> [String: Int] {
        let cache = folder.appendingPathComponent("word-frequencies-v1.json")
        if let counts = readWordFrequencies(at: cache) { return counts }
        let data = try Data(contentsOf: folder.appendingPathComponent("text.json"))
        let book = try JSONDecoder().decode(Book.self, from: data)
        let counts = try wordFrequencies(in: book)
        cacheWordFrequencies(counts, at: cache)
        return counts
    }

    private static func readWordFrequencies(at url: URL) -> [String: Int]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) }
    }

    private static func wordFrequencies(in book: Book) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for chapter in book.chapters {
            try Task.checkCancellation()
            for sentence in chapter.sentences {
                WordForms.count(in: sentence, into: &counts)
            }
        }
        return counts
    }

    private static func cacheWordFrequencies(_ counts: [String: Int], at url: URL) {
        // The index is derived from the EPUB text and can always be regenerated.
        if let encoded = try? JSONEncoder().encode(counts) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
}
