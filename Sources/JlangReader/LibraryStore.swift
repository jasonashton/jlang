import CryptoKit
import Foundation
import FSRS

public struct LibraryBook: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public fileprivate(set) var author: String?
    public let sentenceCount: Int
    public fileprivate(set) var hasCover: Bool
    public fileprivate(set) var metadataSource: URL?
    public fileprivate(set) var wolneLekturyURL: URL?
    public let importedAt: Date
    public fileprivate(set) var lastOpenedAt: Date?
    public fileprivate(set) var position: ReadingPosition
    public fileprivate(set) var sentenceNumber: Int
    public fileprivate(set) var finishedAt: Date?
}

public struct ReadingSession: Sendable {
    public let book: Book
    public fileprivate(set) var entry: LibraryBook
}

public struct BookDetails: Sendable {
    public let entry: LibraryBook
    public let chapterCount: Int
    public let chapterTitle: String
    public let chapterSentenceCount: Int
    public let isbn: String?
    public let language: String?
}

public actor LibraryStore {
    private struct Catalog: Codable {
        var entries: [LibraryBook] = []
        var openBookID: String?
        var encounteredForms: Set<String>?
        var wordEncounters: [String: Int]?
        var readingActivity: [Int: ReadingActivity]?
        var lingQStreak: LingQStreak?
    }

    private struct ReadingActivity: Codable {
        var words = 0
        var sentences = 0
        var pace: ReadingPace?
    }

    private struct BookFrequency {
        var occurrences = 0
        var books = 0
    }

    private let directory: URL
    private let calendar: Calendar
    private var catalog: Catalog?
    private var session: ReadingSession?
    private var cards: [String: StoredWordCard]?
    private var reviewHistory: VocabularyReviewHistory?
    private var activeStudy: ActiveStudyHistory?
    private var vocabularyCoverage: [String: BookVocabularyCoverage]?
    private var coverageTasks: [String: Task<BookVocabularyCoverage, Error>] = [:]

    public init(directory: URL, calendar: Calendar = .autoupdatingCurrent) {
        self.directory = directory
        self.calendar = calendar
    }

    public nonisolated func coverURL(for book: LibraryBook) -> URL? {
        book.hasCover ? bookDirectory(book.id).appendingPathComponent("cover") : nil
    }

    public func books() throws -> [LibraryBook] {
        try loadCatalog().entries.sorted {
            ($0.lastOpenedAt ?? $0.importedAt) > ($1.lastOpenedAt ?? $1.importedAt)
        }
    }

    public func resume() throws -> ReadingSession? {
        let catalog = try loadCatalog()
        guard let id = catalog.openBookID else { return nil }
        return try open(id)
    }

    @discardableResult
    public func importBook(from source: URL, wolneLekturyBook: WolneLekturyBook? = nil) throws -> ReadingSession {
        var next = try loadCatalog()
        let catalogURL = wolneLekturyBook?.url
        let catalogAuthor = wolneLekturyBook.flatMap { $0.author.isEmpty ? nil : $0.author }
        if let catalogURL, let index = next.entries.firstIndex(where: { $0.wolneLekturyURL == catalogURL }) {
            return try openBook(at: index, in: next)
        }

        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

        let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let archivedBook = staging.appendingPathComponent("original.epub")
        try FileManager.default.copyItem(at: source, to: archivedBook)
        let id = try fingerprint(archivedBook)
        if let index = next.entries.firstIndex(where: { $0.id == id }) {
            if let catalogURL {
                next.entries[index].wolneLekturyURL = catalogURL
                next.entries[index].author = next.entries[index].author ?? catalogAuthor
            }
            return try openBook(at: index, in: next)
        }

        let fallbackTitle = wolneLekturyBook?.title ?? source.deletingPathExtension().lastPathComponent
        let imported = try EPUB.read(from: archivedBook, fallbackTitle: fallbackTitle)
        let book = imported.book
        try JSONEncoder().encode(book).write(to: staging.appendingPathComponent("text.json"), options: .atomic)
        try imported.cover?.write(to: staging.appendingPathComponent("cover"), options: .atomic)
        let entry = LibraryBook(
            id: id, title: book.title, author: book.author ?? catalogAuthor, sentenceCount: book.sentenceCount,
            hasCover: imported.cover != nil, metadataSource: nil, wolneLekturyURL: catalogURL,
            importedAt: .now, lastOpenedAt: .now,
            position: ReadingPosition(), sentenceNumber: 1
        )
        next.entries.append(entry)
        next.openBookID = id

        // Promote the documents before publishing the catalog entry.
        let destination = bookDirectory(id)
        if FileManager.default.fileExists(atPath: destination.path) {
            // A previous import may have stopped after moving the files but before committing the catalog.
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staging, to: destination)
        do {
            try save(next)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        let opened = ReadingSession(book: book, entry: entry)
        session = opened
        return opened
    }

    public func open(_ id: String) throws -> ReadingSession {
        let next = try loadCatalog()
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try openBook(at: index, in: next)
    }

    private func openBook(at index: Int, in catalog: Catalog) throws -> ReadingSession {
        var next = catalog
        let book = try readBook(for: &next.entries[index])
        next.entries[index].lastOpenedAt = .now
        next.openBookID = next.entries[index].id
        try save(next)
        let opened = ReadingSession(book: book, entry: next.entries[index])
        session = opened
        return opened
    }

    public func move(
        to position: ReadingPosition, passing sentences: Range<Int>? = nil,
        readingSeconds: TimeInterval? = nil, on date: Date = .now
    ) throws -> ReadingSession {
        try updatePosition(to: position, passing: sentences, readingSeconds: readingSeconds, on: date, finishing: false)
    }

    public func finish(
        passing sentences: Range<Int>, readingSeconds: TimeInterval? = nil, on date: Date = .now
    ) throws -> ReadingSession {
        guard let session, let last = session.book.chapters.last else { throw CocoaError(.fileReadCorruptFile) }
        let position = ReadingPosition(chapter: session.book.chapters.count - 1, sentence: last.sentences.count - 1)
        return try updatePosition(to: position, passing: sentences, readingSeconds: readingSeconds, on: date, finishing: true)
    }

    private func updatePosition(
        to position: ReadingPosition, passing sentences: Range<Int>?, readingSeconds: TimeInterval?,
        on date: Date, finishing: Bool
    ) throws -> ReadingSession {
        var next = try loadCatalog()
        guard var opened = session, opened.book.contains(position),
              let index = next.entries.firstIndex(where: { $0.id == opened.entry.id }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if finishing, opened.entry.finishedAt != nil { return opened }
        if !finishing, position == opened.entry.position { return opened }
        let ordinal = opened.book.ordinal(at: position)
        if let sentences, finishing || ordinal > opened.entry.sentenceNumber {
            let chapter = opened.book.chapters[opened.entry.position.chapter]
            guard sentences.contains(opened.entry.position.sentence), sentences.lowerBound >= 0,
                  sentences.upperBound <= chapter.sentences.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let last = ReadingPosition(chapter: opened.entry.position.chapter, sentence: sentences.upperBound - 1)
            if finishing {
                guard position == last else { throw CocoaError(.fileReadCorruptFile) }
                opened.entry.finishedAt = date
            } else {
                guard position == opened.book.position(after: last) else { throw CocoaError(.fileReadCorruptFile) }
            }
            recordReading(chapter.sentences[sentences], readingSeconds: readingSeconds,
                          studyDay: try studyDay(for: date), in: &next)
        }
        opened.entry.position = position
        opened.entry.sentenceNumber = ordinal
        next.entries[index] = opened.entry
        try save(next)
        session = opened
        return opened
    }

    private func recordReading(
        _ passage: ArraySlice<String>, readingSeconds: TimeInterval?, studyDay day: Int, in catalog: inout Catalog
    ) {
        var encounters = catalog.wordEncounters ?? [:]
        var words = 0
        for text in passage {
            words += WordForms.count(in: text, into: &encounters)
        }
        var activity = catalog.readingActivity ?? [:]
        var entry = activity[day, default: ReadingActivity()]
        entry.words += words
        entry.sentences += passage.count
        if words > 0, let readingSeconds, (1...300).contains(readingSeconds) {
            var pace = entry.pace ?? ReadingPace()
            pace.add(ReadingPace(words: words, seconds: readingSeconds))
            entry.pace = pace
        }
        activity[day] = entry
        catalog.wordEncounters = encounters
        catalog.readingActivity = activity
    }

    public func closeBook() throws {
        var next = try loadCatalog()
        next.openBookID = nil
        try save(next)
        session = nil
    }

    public func details(for id: String) throws -> BookDetails {
        var next = try loadCatalog()
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let previous = next.entries[index]
        let book: Book
        if let session, session.entry.id == id {
            book = session.book
        } else {
            book = try readBook(for: &next.entries[index])
        }
        let entry = next.entries[index]
        if entry != previous { try save(next) }
        let chapter = book.chapters[entry.position.chapter]
        return BookDetails(
            entry: entry, chapterCount: book.chapters.count, chapterTitle: chapter.title,
            chapterSentenceCount: chapter.sentences.count, isbn: book.isbn, language: book.language
        )
    }

    public func addMetadata(_ match: BookMetadataLookup.Match, to id: String) throws {
        var next = try loadCatalog()
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if next.entries[index].author == nil { next.entries[index].author = match.author }
        if !next.entries[index].hasCover, let cover = match.cover {
            try cover.write(to: bookDirectory(id).appendingPathComponent("cover"), options: .atomic)
            next.entries[index].hasCover = true
        }
        next.entries[index].metadataSource = match.source
        try save(next)
        if session?.entry.id == id { session?.entry = next.entries[index] }
    }

    public func wordCard(for word: String) throws -> WordCard {
        let spelling = WordForms.key(for: word)
        return try wordCards(forSpellings: [spelling])[spelling] ?? WordCard()
    }

    public func wordCards(forSpellings spellings: Set<String>) throws -> [String: WordCard] {
        let cards = try loadWordCards()
        let catalog = try loadCatalog()
        return Dictionary(uniqueKeysWithValues: spellings.map { spelling in
            var card = cards[spelling]?.card ?? WordCard()
            if card.status == .unencountered,
               catalog.wordEncounters?[spelling] != nil || catalog.encounteredForms?.contains(spelling) == true {
                card.status = .encountered
            }
            return (spelling, card)
        })
    }

    public func reviewCards(for word: String) throws -> [VocabularyReviewCard] {
        let spelling = WordForms.key(for: word)
        return try reviewCards(forSpelling: spelling, history: loadReviewHistory())
    }

    private func reviewCards(forSpelling spelling: String, history: VocabularyReviewHistory) throws -> [VocabularyReviewCard] {
        guard let vocabulary = try loadWordCards()[spelling]?.card, vocabulary.status != .ignored else { return [] }
        if let entry = history.entries[spelling] { return [entry.card(for: spelling)] }
        guard vocabulary.status == .learning else { return [] }
        return newReviewCards(for: spelling, vocabulary: vocabulary, meanings: PolishDictionary.meanings(for: spelling))
    }

    private func newReviewCards(
        for spelling: String, vocabulary: WordCard, meanings: [DictionaryMeaning]
    ) -> [VocabularyReviewCard] {
        let customMeaning = vocabulary.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customMeaning.isEmpty {
            return [.init(spelling: spelling, meaning: customMeaning, headword: nil, due: nil, lastEventID: nil)]
        }

        var choices: [VocabularyReviewCard] = []
        for entry in meanings where entry.allowsInlineGloss {
            for gloss in entry.gloss.split(whereSeparator: \.isNewline) {
                let meaning = gloss.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !meaning.isEmpty, !meaning.hasPrefix("synonym of "), !meaning.hasPrefix("alternative form of ") else {
                    continue
                }
                let choice = VocabularyReviewCard(spelling: spelling, meaning: meaning, headword: entry.headword,
                                                  due: nil, lastEventID: nil)
                if !choices.contains(choice) { choices.append(choice) }
            }
        }
        return choices
    }

    public func enrolledReviews() throws -> [VocabularyReviewItem] {
        let words = try loadWordCards()
        return try loadReviewHistory().entries.compactMap { spelling, entry in
            guard let status = words[spelling]?.card.status, status != .ignored else { return nil }
            return VocabularyReviewItem(card: entry.card(for: spelling), status: status)
        }.sorted {
            let left = $0.card.due ?? .distantFuture
            let right = $1.card.due ?? .distantFuture
            return left == right ? $0.id < $1.id : left < right
        }
    }

    public func reviewProgress(on date: Date = .now) throws -> VocabularyReviewProgress {
        let cutoff = try studyDayEnd()
        let day = cutoff.studyDate(containing: date, calendar: calendar)
        var reviewed = 0
        var recalled = 0
        for entry in try loadReviewHistory().entries.values {
            for event in entry.events.reversed() {
                guard cutoff.studyDate(containing: event.date, calendar: calendar) >= day else { break }
                guard event.date <= date else { continue }
                reviewed += 1
                if event.grade == .recalled { recalled += 1 }
            }
        }
        return VocabularyReviewProgress(reviewed: reviewed, recalled: recalled)
    }

    public func reviewDetails(for card: VocabularyReviewCard) async throws -> VocabularyReviewDetails {
        async let example = reviewExample(for: card.spelling)
        let meanings = PolishDictionary.meanings(for: card.spelling).filter { meaning in
            card.headword == nil || meaning.headword == card.headword
        }
        let exact = meanings.filter { $0.gloss.split(whereSeparator: \.isNewline).contains { $0 == card.meaning } }
        let entry = exact.count == 1 ? exact.first : meanings.count == 1 ? meanings.first : nil
        let form = entry.map { PolishDictionary.inflections(for: card.spelling, entry: $0) } ?? []
        return try await VocabularyReviewDetails(headword: card.headword ?? entry?.headword,
                                                 partOfSpeech: entry?.partOfSpeechLabel,
                                                 inflections: form, example: example)
    }

    public func reviewExample(for word: String) async throws -> VocabularySource? {
        let spelling = WordForms.key(for: word)
        if let saved = try loadWordCards()[spelling]?.source { return saved }
        guard !spelling.isEmpty else { return nil }
        let books = try self.books().map { ($0.title, bookDirectory($0.id).appendingPathComponent("text.json")) }
        let worker = Task.detached(priority: .userInitiated) { () throws -> VocabularySource? in
            for (title, file) in books {
                try Task.checkCancellation()
                guard let data = try? Data(contentsOf: file),
                      let book = try? JSONDecoder().decode(Book.self, from: data) else { continue }
                if let sentence = try Self.reviewSentence(in: book, spelling: spelling) {
                    return VocabularySource(bookTitle: title, sentence: sentence)
                }
            }
            return nil
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func reviewSentence(in book: Book, spelling: String) throws -> String? {
        for chapter in book.chapters {
            try Task.checkCancellation()
            for sentence in chapter.sentences where sentence.range(of: spelling, options: .caseInsensitive) != nil {
                if WordForms.ranges(in: sentence).contains(where: { WordForms.key(for: String(sentence[$0])) == spelling }) {
                    return sentence
                }
            }
        }
        return nil
    }

    public func rankedNewReviewWords() async throws -> [String] {
        let history = try loadReviewHistory()
        let spellings = try loadWordCards().compactMap { spelling, record in
            record.card.status == .learning && !spelling.contains(" ") && history.entries[spelling] == nil ? spelling : nil
        }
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
        let enrolled = try enrolledReviews()
        if let due = enrolled.first(where: { ($0.card.due ?? .distantFuture) <= date }) { return due }
        let history = try loadReviewHistory()
        guard try introducedReviews(in: history, on: date) < newLimit else { return nil }
        return try newReviewCandidates(rankedWords: rankedWords, limit: 1, matching: 1...1).first
    }

    public func ambiguousReviewWords(rankedWords: [String], limit: Int) throws -> [String] {
        try newReviewCandidates(rankedWords: rankedWords, limit: limit, matching: 2...Int.max).map(\.id)
    }

    private func newReviewCandidates(
        rankedWords: [String], limit: Int, matching choiceCount: ClosedRange<Int>
    ) throws -> [VocabularyReviewItem] {
        guard limit > 0 else { return [] }
        let history = try loadReviewHistory()
        let words = try loadWordCards()
        let candidates = rankedWords.filter { history.entries[$0] == nil && words[$0]?.card.status == .learning }
        var results: [VocabularyReviewItem] = []
        for start in stride(from: 0, to: candidates.count, by: 32) {
            try Task.checkCancellation()
            let batch = candidates[start..<min(start + 32, candidates.count)]
            let meanings = PolishDictionary.meanings(forSpellings: Set(batch))
            for spelling in batch {
                guard let word = words[spelling]?.card else { continue }
                let choices = newReviewCards(for: spelling, vocabulary: word, meanings: meanings[spelling] ?? [])
                if choiceCount.contains(choices.count), let first = choices.first {
                    results.append(VocabularyReviewItem(card: first, status: word.status))
                    if results.count == limit { return results }
                }
            }
        }
        return results
    }

    private func introducedReviews(in history: VocabularyReviewHistory, on date: Date) throws -> Int {
        let cutoff = try studyDayEnd()
        let day = cutoff.studyDate(containing: date, calendar: calendar)
        return history.entries.values.filter { entry in
            entry.events.first.map { cutoff.studyDate(containing: $0.date, calendar: calendar) == day } ?? false
        }.count
    }

    public func gradeReview(
        _ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade, id: UUID, on date: Date = .now,
        newLimit: Int? = nil
    ) throws -> VocabularyReviewCard {
        var history = try loadReviewHistory()
        let spelling = card.spelling
        if let entry = history.entries[spelling], entry.events.contains(where: { $0.id == id }) {
            return entry.card(for: spelling)
        }
        guard try reviewCards(forSpelling: spelling, history: history).contains(card) else {
            throw VocabularyReviewError.cardChanged
        }
        if let due = card.due, due > date { throw VocabularyReviewError.notDue }
        if card.due == nil, let newLimit, try introducedReviews(in: history, on: date) >= newLimit {
            throw VocabularyReviewError.dailyLimitReached
        }

        var entry = history.entries[spelling] ?? .init(meaning: card.meaning, headword: card.headword,
                                                       state: FSRSDefaults().createEmptyCard(now: date))
        let result = try FSRS(parameters: history.parameters).next(card: entry.state, now: date, grade: grade.rating)
        entry.state = result.card
        entry.events.append(.init(id: id, date: date, grade: grade, due: result.card.due))
        history.entries[spelling] = entry
        try JSONEncoder().encode(history).write(to: reviewHistoryURL, options: .atomic)
        reviewHistory = history
        return entry.card(for: spelling)
    }

    private var reviewHistoryURL: URL { directory.appendingPathComponent("vocabulary-reviews.json") }

    private func loadReviewHistory() throws -> VocabularyReviewHistory {
        if let reviewHistory { return reviewHistory }
        let history: VocabularyReviewHistory
        do {
            history = try JSONDecoder().decode(VocabularyReviewHistory.self, from: Data(contentsOf: reviewHistoryURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            history = VocabularyReviewHistory()
        }
        reviewHistory = history
        return history
    }

    public func savedVocabulary() throws -> [SavedVocabularyEntry] {
        let polish = Locale(identifier: "pl_PL")
        return try loadWordCards().compactMap { spelling, record -> SavedVocabularyEntry? in
            guard !spelling.contains(" ") else { return nil }
            return SavedVocabularyEntry(id: spelling, card: record.card, source: record.source,
                                        knownOrigin: record.knownOrigin)
        }.sorted { $0.id.compare($1.id, locale: polish) == .orderedAscending }
    }

    public func cachedBookVocabularyCoverage() -> [String: BookVocabularyCoverage] {
        if let vocabularyCoverage { return vocabularyCoverage }
        let loaded = (try? Data(contentsOf: coverageURL)).flatMap {
            try? JSONDecoder().decode([String: BookVocabularyCoverage].self, from: $0)
        } ?? [:]
        vocabularyCoverage = loaded
        return loaded
    }

    public func bookVocabularyCoverage(
        for book: LibraryBook, force: Bool = false, on date: Date = .now
    ) async throws -> BookVocabularyCoverage {
        let folder = bookDirectory(book.id)
        return try await refreshCoverage(key: BookVocabularyCoverage.key(for: book), force: force, on: date) {
            try Self.wordFrequencies(in: folder)
        }
    }

    public func bookVocabularyCoverage(
        for book: WolneLekturyBook, force: Bool = false, on date: Date = .now
    ) async throws -> BookVocabularyCoverage {
        if let imported = try loadCatalog().entries.first(where: { $0.wolneLekturyURL == book.url }) {
            return try await bookVocabularyCoverage(for: imported, force: force, on: date)
        }
        let key = BookVocabularyCoverage.key(for: book)
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = directory.appendingPathComponent("wolne-lektury-word-frequencies", isDirectory: true)
        let index = folder.appendingPathComponent("\(digest)-v1.json")
        return try await refreshCoverage(key: key, force: force, on: date) {
            if let counts = Self.readWordFrequencies(at: index) { return counts }
            let file = try await WolneLektury.downloadEPUB(for: book)
            defer { try? FileManager.default.removeItem(at: file) }
            let book = try EPUB.read(from: file, fallbackTitle: book.title).book
            let counts = try Self.wordFrequencies(in: book)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.cacheWordFrequencies(counts, at: index)
            return counts
        }
    }

    private var coverageURL: URL { directory.appendingPathComponent("book-vocabulary-coverage-v1.json") }

    private func refreshCoverage(
        key: String, force: Bool, on date: Date,
        frequencies: @escaping @Sendable () async throws -> [String: Int]
    ) async throws -> BookVocabularyCoverage {
        if let task = coverageTasks[key] { return try await task.value }
        if !force, let cached = cachedBookVocabularyCoverage()[key],
           (0..<24 * 60 * 60).contains(date.timeIntervalSince(cached.checkedAt)) {
            return cached
        }
        let cards = try loadWordCards()
        let task = Task.detached(priority: .utility) {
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
        coverageTasks[key] = task
        defer { coverageTasks[key] = nil }
        let result = try await task.value
        var next = cachedBookVocabularyCoverage()
        next[key] = result
        vocabularyCoverage = next
        if let data = try? JSONEncoder().encode(next) {
            try? data.write(to: coverageURL, options: .atomic)
        }
        return result
    }

    public func vocabularyFrequencies(for spellings: Set<String>) async throws -> [String: VocabularyFrequency] {
        guard !spellings.isEmpty else { return [:] }
        let folders = try loadCatalog().entries.map { bookDirectory($0.id) }
        let worker = Task.detached(priority: .utility) {
            var totals: [String: BookFrequency] = [:]
            for folder in folders {
                try Task.checkCancellation()
                for (spelling, count) in try Self.wordFrequencies(in: folder) where spellings.contains(spelling) {
                    totals[spelling, default: BookFrequency()].occurrences += count
                    totals[spelling, default: BookFrequency()].books += 1
                }
            }
            return (totals, try PolishFictionFrequency.rates(for: spellings))
        }
        let (totals, fictionRates) = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        let seen = try loadCatalog().wordEncounters ?? [:]
        return Dictionary(uniqueKeysWithValues: spellings.map { spelling in
            (spelling, VocabularyFrequency(seen: seen[spelling, default: 0],
                                          libraryOccurrences: totals[spelling]?.occurrences ?? 0,
                                          books: totals[spelling]?.books ?? 0,
                                          fictionPerMillion: fictionRates[spelling]))
        })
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
        var next = try loadWordCards()
        let spelling = WordForms.key(for: word)
        var record = next[spelling] ?? StoredWordCard(card: WordCard())
        let previous = record.card
        var saved = card
        if previous.wasLearning == true || previous.status == .learning || card.status == .learning {
            saved.wasLearning = true
        }
        record.update(saved, on: try studyDay(for: date))
        if saved.status == .learning, record.source == nil { record.source = source }
        next[spelling] = record
        try saveCards(next)
        return SavedVocabularyEntry(id: spelling, card: saved, source: record.source,
                                    knownOrigin: record.knownOrigin)
    }

    public func previewLingQ(_ source: LingQImport) throws -> LingQImportSummary {
        try mergeLingQ(source, save: false)
    }

    public func importLingQ(_ source: LingQImport) throws -> LingQImportSummary {
        try mergeLingQ(source, save: true)
    }

    private func mergeLingQ(_ source: LingQImport, save: Bool) throws -> LingQImportSummary {
        var next = try loadWordCards()
        var result = LingQImportSummary()
        for entry in source.entries {
            if var existing = next[entry.id] {
                if existing.mergeLingQ(entry) {
                    next[entry.id] = existing
                    result.updated += 1
                } else {
                    result.unchanged += 1
                }
            } else {
                next[entry.id] = StoredWordCard(lingQ: entry)
                result.new += 1
            }
        }
        if save, result.new + result.updated > 0 { try saveCards(next) }
        return result
    }

    public func importedPhrases() throws -> [ImportedPhrase] {
        try loadWordCards().compactMap { spelling, record in
            spelling.contains(" ") ? ImportedPhrase(id: spelling, card: record.card) : nil
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public func transferLingQStreak(days: Int, lastGoalWasToday: Bool, on date: Date = .now) throws {
        guard LingQImport.validStreak(days),
              let anchor = calendar.date(byAdding: .day, value: lastGoalWasToday ? 0 : -1, to: date) else {
            throw LingQImport.ImportError.invalidStreak
        }
        var next = try loadCatalog()
        next.lingQStreak = LingQStreak(days: days, lastStudyDay: calendar.studyDay(for: anchor))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try save(next)
    }

    public func enableActiveStudy(on date: Date = .now) throws -> StudyGoal {
        if let history = try loadActiveStudy() { return history.goal }
        let today = calendar.studyDay(for: date)
        let catalog = try loadCatalog()
        let hadReading = (catalog.readingActivity?[today]?.words ?? 0) > 0
        let hadVocabulary = try loadWordCards().contains { spelling, record in
            let milestones = record.milestones
            return !spelling.contains(" ") && (milestones.added == today || milestones.learned == today || milestones.known == today)
        }
        let history = ActiveStudyHistory(firstDay: today, firstDayWasAlreadyEarned: hadReading || hadVocabulary)
        try saveActiveStudy(history)
        return history.goal
    }

    public func setStudyGoal(_ goal: StudyGoal, on date: Date = .now) throws {
        guard var history = try loadActiveStudy() else { return }
        let studyDate = history.dayEnd.studyDate(containing: date, calendar: calendar)
        history.setGoal(goal, today: calendar.studyDay(for: studyDate))
        try saveActiveStudy(history)
    }

    public func studyDayEnd() throws -> StudyDayEnd {
        try loadActiveStudy()?.dayEnd ?? .midnight
    }

    public func setStudyDayEnd(_ dayEnd: StudyDayEnd, on date: Date = .now) throws {
        _ = try enableActiveStudy(on: date)
        guard var history = try loadActiveStudy() else { return }
        history.dayEndMinutes = dayEnd.minutesAfterMidnight
        try saveActiveStudy(history)
    }

    private func studyDay(for date: Date) throws -> Int {
        try calendar.studyDay(for: studyDayEnd().studyDate(containing: date, calendar: calendar))
    }

    public func todayStudyProgress(on date: Date = .now) throws -> DailyStudyProgress {
        let history = try loadActiveStudy()
        let studyDate = (history?.dayEnd ?? .midnight).studyDate(containing: date, calendar: calendar)
        return DailyStudyProgress(goal: history?.goal ?? .five,
                                  activeSeconds: history?.days[calendar.studyDay(for: studyDate)]?.seconds ?? 0)
    }

    @discardableResult
    public func recordActiveStudy(_ interval: DateInterval, today: Date = .now) throws -> DailyStudyProgress {
        guard interval.duration > 0, interval.duration <= 300,
              var history = try loadActiveStudy() else { return try todayStudyProgress(on: today) }
        var start = interval.start
        while start < interval.end, let boundary = history.dayEnd.nextBoundary(after: start, calendar: calendar),
              boundary > start {
            let end = min(boundary, interval.end)
            let studyDate = history.dayEnd.studyDate(containing: start, calendar: calendar)
            history.add(seconds: end.timeIntervalSince(start), on: calendar.studyDay(for: studyDate))
            start = end
        }
        try saveActiveStudy(history)
        return try todayStudyProgress(on: today)
    }

    public func readingPace(on date: Date = .now) throws -> ReadingPace {
        let endOfStudyDay = try studyDayEnd()
        let today = endOfStudyDay.studyDate(containing: date, calendar: calendar)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let recentDays = calendar.studyDay(for: start)...calendar.studyDay(for: today)
        var recent = ReadingPace()
        var history = ReadingPace()
        for (day, activity) in try loadCatalog().readingActivity ?? [:] {
            guard day <= recentDays.upperBound, let pace = activity.pace else { continue }
            history.add(pace)
            if recentDays.contains(day) { recent.add(pace) }
        }
        return recent.seconds >= ReadingTimeEstimate.minimumPaceSeconds ? recent : history
    }

    public func statistics(
        for period: StudyPeriod, containing date: Date, today: Date = .now
    ) throws -> StudyStatistics {
        let catalog = try loadCatalog()
        let activeStudy = try loadActiveStudy()
        let reading = catalog.readingActivity ?? [:]
        var daily = reading.mapValues {
            StudyTotals(wordsRead: $0.words, sentencesRead: $0.sentences, readingPace: $0.pace ?? ReadingPace())
        }
        for (day, activity) in activeStudy?.days ?? [:] {
            daily[day, default: StudyTotals()].activeSeconds = activity.seconds
        }
        var known = 0
        var learning = 0
        for (spelling, record) in try loadWordCards() where !spelling.contains(" ") {
            if record.card.status == .learned { known += 1 }
            if record.card.status == .learning { learning += 1 }
            if let added = record.milestones.added, added > 0 { daily[added, default: StudyTotals()].wordsAdded += 1 }
            if let learned = record.milestones.learned, learned > 0 { daily[learned, default: StudyTotals()].wordsLearned += 1 }
            if let known = record.milestones.known, known > 0 { daily[known, default: StudyTotals()].newKnownWords += 1 }
        }
        let studyDate = (activeStudy?.dayEnd ?? .midnight).studyDate(containing: today, calendar: calendar)
        return StudyStatistics(daily: daily, knownWords: known, learningWords: learning,
                               period: period, containing: date, today: studyDate, calendar: calendar,
                               lingQStreak: catalog.lingQStreak, activeStudy: activeStudy)
    }

    private var activeStudyURL: URL { directory.appendingPathComponent("active-study.json") }

    private func loadActiveStudy() throws -> ActiveStudyHistory? {
        if let activeStudy { return activeStudy }
        do {
            let history = try JSONDecoder().decode(ActiveStudyHistory.self, from: Data(contentsOf: activeStudyURL))
            activeStudy = history
            return history
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func saveActiveStudy(_ history: ActiveStudyHistory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: activeStudyURL, options: .atomic)
        activeStudy = history
    }

    private func readBook(for entry: inout LibraryBook) throws -> Book {
        let folder = bookDirectory(entry.id)
        let textURL = folder.appendingPathComponent("text.json")
        let data = try Data(contentsOf: textURL)
        var book = try JSONDecoder().decode(Book.self, from: data)
        if book.includesNavigation == nil,
           let imported = try? EPUB.read(from: folder.appendingPathComponent("original.epub"), fallbackTitle: entry.title),
           book.chapters.flatMap(\.sentences) == imported.book.chapters.flatMap(\.sentences) {
            if !entry.hasCover, let cover = imported.cover {
                try cover.write(to: folder.appendingPathComponent("cover"), options: .atomic)
                entry.hasCover = true
            }
            try JSONEncoder().encode(imported.book).write(to: textURL, options: .atomic)
            book = imported.book
        }
        guard let position = book.position(ofOrdinal: entry.sentenceNumber) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        entry.position = position
        return book
    }

    private static func wordFrequencies(in folder: URL) throws -> [String: Int] {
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

    private var wordCardsURL: URL { directory.appendingPathComponent("word-cards.json") }

    private func saveCards(_ next: [String: StoredWordCard]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: wordCardsURL, options: .atomic)
        cards = next
    }

    private func loadWordCards() throws -> [String: StoredWordCard] {
        if let cards { return cards }
        do {
            let loaded = try JSONDecoder().decode([String: StoredWordCard].self, from: Data(contentsOf: wordCardsURL))
            cards = loaded
            return loaded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            cards = [:]
            return [:]
        }
    }

    private nonisolated func bookDirectory(_ id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    private var catalogURL: URL { directory.appendingPathComponent("library.json") }

    private func loadCatalog() throws -> Catalog {
        if let catalog { return catalog }
        let loaded: Catalog
        do {
            loaded = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            loaded = Catalog()
        }
        catalog = loaded
        return loaded
    }

    private func save(_ next: Catalog) throws {
        try JSONEncoder().encode(next).write(to: catalogURL, options: .atomic)
        catalog = next
    }

    private func fingerprint(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
