import Foundation
import JlangReader

@Observable
@MainActor
final class LibraryModel {
    let store: LibraryStore
    let speech: PolishSpeech
    let chapterAudio: ChapterAudioController
    let wolneLektury: WolneLekturyModel
    let study: StudyModel

    var books: [LibraryBook] = []
    var session: ReadingSession?
    var isReady = false
    var isImporting = false
    var isNavigating = false
    var errorMessage: String?

    private var metadataAttempts: Set<String> = []
    private(set) var metadataInProgress: Set<String> = []
    private(set) var vocabularyRevision = 0
    private(set) var coverageRevision = 0
    private(set) var bookVocabularyCoverage: [String: BookVocabularyCoverage] = [:]

    var isBusy: Bool { isImporting || isNavigating }

    init() {
        let store = LibraryStore(directory: URL.applicationSupportDirectory.appending(path: "jlang", directoryHint: .isDirectory))
        let speech = PolishSpeech()
        let chapterAudio = ChapterAudioController(speech: speech)
        let study = StudyModel(store: store)
        self.store = store
        self.speech = speech
        self.chapterAudio = chapterAudio
        self.wolneLektury = WolneLekturyModel()
        self.study = study
        study.onError = { [weak self] message in self?.errorMessage = message }
        chapterAudio.currentSession = { [weak self] in self?.session }
        chapterAudio.isBusy = { [weak self] in self?.isBusy ?? true }
        chapterAudio.onAdvance = { [weak self] next in await self?.move(to: next, passing: nil) }
    }

    func start() async {
        guard !isReady else { return }
        bookVocabularyCoverage = await store.cachedBookVocabularyCoverage()
        coverageRevision += 1
        do {
            books = try await store.books()
            session = try await store.resume()
            try await study.start()
        } catch {
            errorMessage = error.localizedDescription
        }
        isReady = true
        if let book = session?.entry ?? books.first(where: { !$0.hasCover || $0.author == nil }) {
            lookUpMetadataIfNeeded(for: book)
        }
    }

    func importBook(_ url: URL) async throws {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        try await showImportedBook(from: url)
    }

    func importWolneLekturyBook(_ book: WolneLekturyBook) async throws {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        if let existing = books.first(where: { $0.wolneLekturyURL == book.url }) {
            session = try await store.open(existing.id)
            books = try await store.books()
            return
        }
        let file = try await WolneLektury.downloadEPUB(for: book)
        defer { try? FileManager.default.removeItem(at: file) }
        try await showImportedBook(from: file, wolneLekturyBook: book)
    }

    private func showImportedBook(from url: URL, wolneLekturyBook: WolneLekturyBook? = nil) async throws {
        session = try await store.importBook(from: url, wolneLekturyBook: wolneLekturyBook)
        books = try await store.books()
        if let book = session?.entry { lookUpMetadataIfNeeded(for: book) }
    }

    func open(_ book: LibraryBook) async {
        await navigate {
            session = try await store.open(book.id)
            books = try await store.books()
            if let book = session?.entry { lookUpMetadataIfNeeded(for: book) }
        }
    }

    func move(to position: ReadingPosition, passing sentences: Range<Int>?) async {
        guard !isBusy, position != session?.entry.position else { return }
        let isAudioPlaying = chapterAudio.state != .idle || speech.playing == .sentence
        let readingSeconds = sentences.flatMap { _ in study.completedReadingTime(isAudioPlaying: isAudioPlaying) }
        defer { study.restartReadingMeasurement() }
        chapterAudio.willMove(to: position)
        await navigate {
            session = try await store.move(to: position, passing: sentences, readingSeconds: readingSeconds)
            if readingSeconds != nil { try await study.refreshReadingPace() }
        }
        chapterAudio.didMove(to: position)
    }

    func finish(passing sentences: Range<Int>) async {
        guard !isBusy else { return }
        let isAudioPlaying = chapterAudio.state != .idle || speech.playing == .sentence
        let readingSeconds = study.completedReadingTime(isAudioPlaying: isAudioPlaying)
        defer { study.restartReadingMeasurement() }
        chapterAudio.stop()
        await navigate {
            session = try await store.finish(passing: sentences, readingSeconds: readingSeconds)
            if readingSeconds != nil { try await study.refreshReadingPace() }
        }
    }

    func close() async {
        chapterAudio.stop()
        await navigate {
            try await store.closeBook()
            books = try await store.books()
            session = nil
        }
    }

    func toggleChapterListening() {
        chapterAudio.toggle()
    }

    func coverURL(for book: LibraryBook) -> URL? {
        store.coverURL(for: book)
    }

    func details(for book: LibraryBook) async throws -> BookDetails {
        let details = try await store.details(for: book.id)
        books = try await store.books()
        return details
    }

    func refreshBookVocabularyCoverage(for book: LibraryBook, force: Bool = false) async throws {
        let coverage = try await store.bookVocabularyCoverage(for: book, force: force)
        bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] = coverage
        coverageRevision += 1
    }

    func refreshBookVocabularyCoverage(for book: WolneLekturyBook, force: Bool) async throws {
        let coverage = try await store.bookVocabularyCoverage(for: book, force: force)
        bookVocabularyCoverage[BookVocabularyCoverage.key(for: book)] = coverage
        coverageRevision += 1
    }

    func fetchMetadata(for book: LibraryBook) async throws -> Bool {
        guard metadataInProgress.insert(book.id).inserted else { return false }
        defer { metadataInProgress.remove(book.id) }
        let details = try await details(for: book)
        guard let match = try await BookMetadataLookup.find(for: details.entry, isbn: details.isbn) else {
            return false
        }
        try await store.addMetadata(match, to: book.id)
        books = try await store.books()
        return true
    }

    func prepareVocabulary(for spellings: Set<String>) async throws -> [String: ReadingVocabulary] {
        async let definitions = runDetached(priority: .userInitiated) {
            PolishDictionary.meanings(forSpellings: spellings)
        }
        let cards = try await store.wordCards(forSpellings: spellings)
        let meanings = await definitions
        return Dictionary(uniqueKeysWithValues: cards.map { spelling, card in
            (spelling, ReadingVocabulary(card: card, meanings: meanings[spelling] ?? []))
        })
    }

    func saveWordCard(_ card: WordCard, for word: String, source: VocabularySource) async throws -> WordCard {
        try await store.saveWordCard(card, for: word, source: source)
    }

    func saveVocabularyEntry(_ card: WordCard, for word: String) async throws -> SavedVocabularyEntry {
        let entry = try await store.saveVocabularyEntry(card, for: word)
        vocabularyRevision += 1
        return entry
    }

    func markReviewWordKnown(_ spelling: String) async throws {
        var word = try await store.wordCard(for: spelling)
        word.status = .learned
        _ = try await store.saveVocabularyEntry(word, for: spelling)
        vocabularyRevision += 1
    }

    func importLingQ(_ source: LingQImport) async throws -> LingQImportSummary {
        let summary = try await store.importLingQ(source)
        if summary.new + summary.updated > 0 { vocabularyRevision += 1 }
        return summary
    }

    private func lookUpMetadataIfNeeded(for book: LibraryBook) {
        guard !book.hasCover || book.author == nil, metadataAttempts.insert(book.id).inserted else { return }
        Task { _ = try? await fetchMetadata(for: book) }
    }

    private func navigate(_ action: () async throws -> Void) async {
        guard !isBusy else { return }
        isNavigating = true
        defer { isNavigating = false }
        do {
            try await action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
