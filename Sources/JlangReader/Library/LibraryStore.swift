import Foundation

/// A book entry tracked in the learner's local library catalog.
public struct LibraryBook: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public internal(set) var author: String?
    public let sentenceCount: Int
    public internal(set) var hasCover: Bool
    public internal(set) var metadataSource: URL?
    public internal(set) var wolneLekturyURL: URL?
    public let importedAt: Date
    public internal(set) var lastOpenedAt: Date?
    public internal(set) var position: ReadingPosition
    public internal(set) var sentenceNumber: Int
    public internal(set) var finishedAt: Date?
}

/// An active book open in the reader alongside its persisted catalog entry.
public struct ReadingSession: Sendable {
    public let book: Book
    public internal(set) var entry: LibraryBook
}

/// Domain errors thrown when reading session operations receive invalid state or bounds.
public enum LibraryStoreError: LocalizedError, Equatable, Sendable {
    case noActiveSession
    case invalidReadingPosition
    case invalidSentenceRange
    case corruptReadingPosition

    public var errorDescription: String? {
        switch self {
        case .noActiveSession: "No book is currently open."
        case .invalidReadingPosition: "That reading position isn’t in this book."
        case .invalidSentenceRange: "The completed reading range doesn’t match the current position."
        case .corruptReadingPosition: "The saved reading position could not be restored."
        }
    }
}

/// Metadata and current chapter progress shown on a book's detail screen.
public struct BookDetails: Sendable {
    public let entry: LibraryBook
    public let chapterCount: Int
    public let chapterTitle: String
    public let chapterSentenceCount: Int
    public let isbn: String?
    public let language: String?
}

/// Actor coordinating persistence across the book catalog, vocabulary, FSRS review, study history, and coverage cache.
public actor LibraryStore {
    private let directory: URL
    private var catalog: BookCatalogStore
    private var study: StudyHistoryStore
    private var vocabulary: VocabularyStore
    private var review: VocabularyReviewStore
    private var coverage: BookCoverageStore

    public init(
        directory: URL,
        calendar: Calendar = .autoupdatingCurrent,
        downloadEPUB: @escaping @Sendable (WolneLekturyBook) async throws -> URL = { try await WolneLektury.downloadEPUB(for: $0) }
    ) {
        self.directory = directory
        self.catalog = BookCatalogStore(directory: directory)
        self.study = StudyHistoryStore(directory: directory, calendar: calendar)
        self.vocabulary = VocabularyStore(directory: directory)
        self.review = VocabularyReviewStore(directory: directory, calendar: calendar)
        self.coverage = BookCoverageStore(directory: directory, downloadEPUB: downloadEPUB)
    }

    func stageBackup(in destination: URL) throws -> [String] {
        try migrateActivityIfNeeded()
        var files = BackupArchive.stores.filter { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) }
        for entry in try catalog.books() {
            guard BackupArchive.validID(entry.id) else { throw BackupError.invalid }
            try FileManager.default.createDirectory(at: destination.appending(path: entry.id), withIntermediateDirectories: false)
            files += [entry.id + "/original.epub", entry.id + "/text.json"]
            if entry.hasCover { files.append(entry.id + "/cover") }
        }
        for path in files {
            try Task.checkCancellation()
            try FileManager.default.copyItem(at: directory.appending(path: path), to: destination.appending(path: path))
        }
        return files
    }

    // MARK: - Library & Reading Session

    public nonisolated func coverURL(for book: LibraryBook) -> URL? {
        book.hasCover ? directory.appendingPathComponent(book.id, isDirectory: true).appendingPathComponent("cover") : nil
    }

    public func books() throws -> [LibraryBook] {
        try catalog.books()
    }

    public func listeningPassages(for id: String) throws -> [ListeningPassage] {
        guard let entry = try catalog.books().first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let url = catalog.bookDirectory(id).appending(path: "text.json")
        let book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: url))
        let boundary = entry.finishedAt == nil ? entry.sentenceNumber : book.sentenceCount + 1
        return ListeningPassage.passages(in: book, before: boundary)
    }

    public func resume() throws -> ReadingSession? {
        try migrateActivityIfNeeded()
        return try catalog.resume()
    }

    @discardableResult
    public func importBook(from source: URL, wolneLekturyBook: WolneLekturyBook? = nil) throws -> ReadingSession {
        try migrateActivityIfNeeded()
        return try catalog.importBook(from: source, wolneLekturyBook: wolneLekturyBook)
    }

    public func open(_ id: String) throws -> ReadingSession {
        try migrateActivityIfNeeded()
        return try catalog.open(id)
    }

    public func move(
        to position: ReadingPosition, passing sentences: Range<Int>? = nil,
        readingSeconds: TimeInterval? = nil, on date: Date = .now
    ) throws -> ReadingSession {
        try migrateActivityIfNeeded()
        return try catalog.updatePosition(to: position, passing: sentences, on: date, finishing: false) { passage in
            try study.recordReading(passage, readingSeconds: readingSeconds, on: date)
        }
    }

    public func finish(
        passing sentences: Range<Int>, readingSeconds: TimeInterval? = nil, on date: Date = .now
    ) throws -> ReadingSession {
        try migrateActivityIfNeeded()
        return try catalog.finish(passing: sentences, on: date) { passage in
            try study.recordReading(passage, readingSeconds: readingSeconds, on: date)
        }
    }

    public func closeBook() throws {
        try migrateActivityIfNeeded()
        try catalog.closeBook()
    }

    public func details(for id: String) throws -> BookDetails {
        try migrateActivityIfNeeded()
        return try catalog.details(for: id)
    }

    public func addMetadata(_ match: BookMetadataLookup.Match, to id: String) throws {
        try migrateActivityIfNeeded()
        try catalog.addMetadata(match, to: id)
    }

    // MARK: - Vocabulary & LingQ

    public func wordCard(for word: String) throws -> WordCard {
        let spelling = WordForms.key(for: word)
        return try wordCards(forSpellings: [spelling])[spelling] ?? WordCard()
    }

    public func wordCards(forSpellings spellings: Set<String>) throws -> [String: WordCard] {
        try migrateActivityIfNeeded()
        let activity = try study.loadActivity()
        return try vocabulary.wordCards(forSpellings: spellings) { spelling in
            activity.wordEncounters?[spelling] != nil || activity.encounteredForms?.contains(spelling) == true
        }
    }

    public func exposureSnapshot(_ sentences: [String], salt: UUID) throws -> [TokenExposure] {
        let forms = sentences.flatMap { sentence in
            WordForms.ranges(in: sentence).map { WordForms.key(for: String(sentence[$0])) }
        }
        let cards = try wordCards(forSpellings: Set(forms))
        let activity = try study.loadActivity()
        let history = try review.loadHistory()
        let grammar = PolishDictionary.grammarCandidates(for: Set(forms), salt: salt)
        let rates = try? PolishFictionFrequency.rates(for: Set(forms))
        return forms.map { form in
            let count = activity.wordEncounters?[form] ?? (activity.encounteredForms?.contains(form) == true ? nil : 0)
            let entry = history.entries[form]
            let analysis = grammar?[form]
            return TokenExposure(
                key: LearningEvent.key(form, salt: salt), status: cards[form]?.status ?? .unencountered,
                encounters: count, reviews: entry?.events.count ?? 0, grammarV1: analysis?.cues,
                morphologyV1: analysis?.tags, families: analysis?.families,
                frequencyBand: rates?[form].map { Int(floor(log10(max(0.01, $0)))) },
                wasLearning: cards[form]?.wasLearning, review: entry.map(ReviewSnapshot.init)
            )
        }
    }

    public func savedVocabulary() throws -> [SavedVocabularyEntry] {
        try vocabulary.savedVocabulary()
    }

    @discardableResult
    public func saveWordCard(
        _ card: WordCard, for word: String, source: VocabularySource? = nil, on date: Date = .now
    ) throws -> WordCard {
        try saveVocabularyEntry(card, for: word, source: source, on: date).card
    }

    public func saveVocabularyEntry(
        _ card: WordCard, for word: String, source: VocabularySource? = nil, on date: Date = .now
    ) throws -> SavedVocabularyEntry {
        try vocabulary.saveEntry(card, for: word, source: source, studyDay: try study.studyDay(for: date))
    }

    public func previewLingQ(_ source: LingQImport) throws -> LingQImportSummary {
        try vocabulary.mergeLingQ(source, save: false)
    }

    public func importLingQ(_ source: LingQImport) throws -> LingQImportSummary {
        try vocabulary.mergeLingQ(source, save: true)
    }

    public func importedPhrases() throws -> [ImportedPhrase] {
        try vocabulary.importedPhrases()
    }

    // MARK: - Vocabulary Review

    public func reviewCards(for word: String) throws -> [VocabularyReviewCard] {
        try review.reviewCards(for: word, cards: try vocabulary.loadCards())
    }

    public func enrolledReviews() throws -> [VocabularyReviewItem] {
        try review.enrolledReviews(cards: try vocabulary.loadCards())
    }

    public func reviewProgress(on date: Date = .now) throws -> VocabularyReviewProgress {
        try review.reviewProgress(cutoff: try study.studyDayEnd(), on: date)
    }

    public func reviewDetails(for card: VocabularyReviewCard) async throws -> VocabularyReviewDetails {
        let example = try await reviewExample(for: card.spelling)
        return VocabularyReviewStore.reviewDetails(for: card, example: example)
    }

    public func reviewExample(for word: String) async throws -> VocabularySource? {
        let spelling = WordForms.key(for: word)
        let savedSource = try vocabulary.loadCards()[spelling]?.source
        let bookFiles = try catalog.books().map { ($0.title, catalog.bookDirectory($0.id).appendingPathComponent("text.json")) }
        return try await VocabularyReviewStore.findExample(for: spelling, savedSource: savedSource, bookFiles: bookFiles)
    }

    public func rankedNewReviewWords() async throws -> [String] {
        let spellings = try review.unrolledLearningSpellings(cards: try vocabulary.loadCards())
        let frequencies = try await vocabularyFrequencies(for: Set(spellings))
        return spellings.sorted {
            let left = frequencies[$0]?.importance ?? 0
            let right = frequencies[$1]?.importance ?? 0
            return left == right ? $0 < $1 : left > right
        }
    }

    public func nextReview(
        rankedWords: [String], newLimit: Int, on date: Date = .now
    ) throws -> VocabularyReviewItem? {
        try review.nextReview(
            rankedWords: rankedWords, newLimit: newLimit,
            cutoff: try study.studyDayEnd(), cards: try vocabulary.loadCards(), on: date
        )
    }

    public func ambiguousReviewWords(rankedWords: [String], limit: Int) throws -> [String] {
        try review.ambiguousReviewWords(rankedWords: rankedWords, limit: limit, cards: try vocabulary.loadCards())
    }

    public func gradeReview(
        _ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade, id: UUID, on date: Date = .now,
        newLimit: Int? = nil
    ) throws -> VocabularyReviewCard {
        try review.gradeReview(
            card, grade, id: id, on: date, newLimit: newLimit,
            cutoff: try study.studyDayEnd(), cards: try vocabulary.loadCards()
        )
    }

    // MARK: - Coverage & Frequencies

    public func cachedBookVocabularyCoverage() -> [String: BookVocabularyCoverage] {
        coverage.cachedCoverage()
    }

    public func bookVocabularyCoverage(
        for book: LibraryBook, force: Bool = false, on date: Date = .now
    ) async throws -> BookVocabularyCoverage {
        let folder = catalog.bookDirectory(book.id)
        return try await refreshCoverage(key: BookVocabularyCoverage.key(for: book), force: force, on: date) {
            try BookCoverageStore.wordFrequencies(in: folder)
        }
    }

    public func bookVocabularyCoverage(
        for book: WolneLekturyBook, force: Bool = false, on date: Date = .now
    ) async throws -> BookVocabularyCoverage {
        if let imported = try catalog.importedBook(for: book.url) {
            return try await bookVocabularyCoverage(for: imported, force: force, on: date)
        }
        return try await refreshCoverage(
            key: BookVocabularyCoverage.key(for: book), force: force, on: date,
            frequencies: coverage.wolneLekturyFrequenciesLoader(for: book)
        )
    }

    public func vocabularyFrequencies(for spellings: Set<String>) async throws -> [String: VocabularyFrequency] {
        guard !spellings.isEmpty else { return [:] }
        try migrateActivityIfNeeded()
        let folders = try catalog.bookDirectories()
        let seen = try study.wordEncounters()
        return try await BookCoverageStore.vocabularyFrequencies(for: spellings, bookFolders: folders, seen: seen)
    }

    private func refreshCoverage(
        key: String, force: Bool, on date: Date,
        frequencies: @escaping @Sendable () async throws -> [String: Int]
    ) async throws -> BookVocabularyCoverage {
        if let task = coverage.inFlight[key] { return try await task.value }
        let cache = coverage.cachedCoverage()
        if let cached = coverage.freshCachedCoverage(for: key, force: force, on: date, cache: cache) {
            return cached
        }
        let cards = try vocabulary.loadCards()
        let task = coverage.makeCoverageTask(cards: cards, on: date, frequencies: frequencies)
        coverage.inFlight[key] = task
        defer { coverage.inFlight[key] = nil }
        let result = try await task.value
        coverage.saveCoverage(result, for: key)
        return result
    }

    // MARK: - Study Time, Goals & Statistics

    public func transferLingQStreak(days: Int, lastGoalWasToday: Bool, on date: Date = .now) throws {
        try migrateActivityIfNeeded()
        try study.transferLingQStreak(days: days, lastGoalWasToday: lastGoalWasToday, on: date)
    }

    public func enableActiveStudy(on date: Date = .now) throws -> StudyGoal {
        try migrateActivityIfNeeded()
        return try study.enableActiveStudy(on: date, cards: try vocabulary.loadCards())
    }

    public func setStudyGoal(_ goal: StudyGoal, on date: Date = .now) throws {
        try study.setStudyGoal(goal, on: date)
    }

    public func studyDayEnd() throws -> StudyDayEnd {
        try study.studyDayEnd()
    }

    public func setStudyDayEnd(_ dayEnd: StudyDayEnd, on date: Date = .now) throws {
        try migrateActivityIfNeeded()
        try study.setStudyDayEnd(dayEnd, on: date, cards: try vocabulary.loadCards())
    }

    public func todayStudyProgress(on date: Date = .now) throws -> DailyStudyProgress {
        try study.todayStudyProgress(on: date)
    }

    @discardableResult
    public func recordActiveStudy(_ interval: DateInterval, today: Date = .now) throws -> DailyStudyProgress {
        try study.recordActiveStudy(interval, today: today)
    }

    public func readingPace(on date: Date = .now) throws -> ReadingPace {
        try migrateActivityIfNeeded()
        return try study.readingPace(on: date)
    }

    public func statistics(
        for period: StudyPeriod, containing date: Date, today: Date = .now
    ) throws -> StudyStatistics {
        try migrateActivityIfNeeded()
        return try study.statistics(for: period, containing: date, today: today, cards: try vocabulary.loadCards())
    }

    private func migrateActivityIfNeeded() throws {
        try study.migrateLegacyActivityIfNeeded(from: &catalog)
    }
}
