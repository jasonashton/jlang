import CryptoKit
import Foundation

public struct LibraryBook: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public fileprivate(set) var author: String?
    public let sentenceCount: Int
    public fileprivate(set) var hasCover: Bool
    public fileprivate(set) var metadataSource: URL?
    public let importedAt: Date
    public fileprivate(set) var lastOpenedAt: Date?
    public fileprivate(set) var position: ReadingPosition
    public fileprivate(set) var sentenceNumber: Int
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
    }

    private let directory: URL
    private var catalog: Catalog?
    private var session: ReadingSession?
    private var cards: [String: WordCard]?

    public init(directory: URL) {
        self.directory = directory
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
    public func importBook(from source: URL) throws -> ReadingSession {
        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

        var next = try loadCatalog()
        let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let archivedBook = staging.appendingPathComponent("original.epub")
        try FileManager.default.copyItem(at: source, to: archivedBook)
        let id = try fingerprint(archivedBook)
        if next.entries.contains(where: { $0.id == id }) {
            return try open(id)
        }

        let imported = try EPUB.read(from: archivedBook, fallbackTitle: source.deletingPathExtension().lastPathComponent)
        let book = imported.book
        try JSONEncoder().encode(book).write(to: staging.appendingPathComponent("text.json"), options: .atomic)
        try imported.cover?.write(to: staging.appendingPathComponent("cover"), options: .atomic)
        let entry = LibraryBook(
            id: id, title: book.title, author: book.author, sentenceCount: book.sentenceCount,
            hasCover: imported.cover != nil, metadataSource: nil, importedAt: .now, lastOpenedAt: .now,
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
        var next = try loadCatalog()
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let book = try readBook(for: &next.entries[index])
        next.entries[index].lastOpenedAt = .now
        next.openBookID = id
        try save(next)
        let opened = ReadingSession(book: book, entry: next.entries[index])
        session = opened
        return opened
    }

    public func move(to position: ReadingPosition, passing sentences: Range<Int>? = nil) throws -> ReadingSession {
        var next = try loadCatalog()
        guard var opened = session, opened.book.contains(position),
              let index = next.entries.firstIndex(where: { $0.id == opened.entry.id }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let ordinal = opened.book.ordinal(at: position)
        if ordinal > opened.entry.sentenceNumber, let sentences {
            let chapter = opened.book.chapters[opened.entry.position.chapter]
            guard sentences.lowerBound >= 0, sentences.upperBound <= chapter.sentences.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var encountered = next.encounteredForms ?? []
            for text in chapter.sentences[sentences] {
                encountered.formUnion(WordForms.ranges(in: text).map { WordForms.key(for: String(text[$0])) })
            }
            next.encounteredForms = encountered
        }
        opened.entry.position = position
        opened.entry.sentenceNumber = ordinal
        next.entries[index] = opened.entry
        try save(next)
        session = opened
        return opened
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
        let encountered = try loadCatalog().encounteredForms
        return Dictionary(uniqueKeysWithValues: spellings.map { spelling in
            var card = cards[spelling] ?? WordCard()
            if card.status == .unencountered, encountered?.contains(spelling) == true {
                card.status = .encountered
            }
            return (spelling, card)
        })
    }

    @discardableResult
    public func saveWordCard(_ card: WordCard, for word: String) throws -> WordCard {
        var next = try loadWordCards()
        let spelling = WordForms.key(for: word)
        let previous = next[spelling]
        var saved = card
        if previous?.wasLearning == true || previous?.status == .learning || card.status == .learning {
            saved.wasLearning = true
        }
        next[spelling] = saved
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: wordCardsURL, options: .atomic)
        cards = next
        return saved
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

    private var wordCardsURL: URL { directory.appendingPathComponent("word-cards.json") }

    private func loadWordCards() throws -> [String: WordCard] {
        if let cards { return cards }
        do {
            let loaded = try JSONDecoder().decode([String: WordCard].self, from: Data(contentsOf: wordCardsURL))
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
