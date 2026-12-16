import CryptoKit
import Foundation

/// Owns the library catalog (`library.json`), imported EPUB files, covers, and active reading session.
struct BookCatalogStore {
    struct Catalog: Codable, Sendable {
        var entries: [LibraryBook] = []
        var openBookID: String?
        // Legacy fields preserved for one-time migration into StudyHistoryStore (`study-activity.json`).
        var encounteredForms: Set<String>?
        var wordEncounters: [String: Int]?
        var readingActivity: [Int: ReadingActivity]?
        var lingQStreak: LingQStreak?

        var hasLegacyActivity: Bool {
            encounteredForms != nil || wordEncounters != nil || readingActivity != nil || lingQStreak != nil
        }

        mutating func clearLegacyActivity() {
            encounteredForms = nil
            wordEncounters = nil
            readingActivity = nil
            lingQStreak = nil
        }
    }

    let directory: URL
    private var file: JSONFileStore<Catalog>
    private(set) var session: ReadingSession?

    init(directory: URL) {
        self.directory = directory
        self.file = JSONFileStore(url: directory.appendingPathComponent("library.json"))
    }

    func bookDirectory(_ id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    mutating func loadCatalog() throws -> Catalog {
        try file.load(default: Catalog.init)
    }

    mutating func saveCatalog(_ catalog: Catalog) throws {
        try file.save(catalog)
    }

    mutating func books() throws -> [LibraryBook] {
        try loadCatalog().entries.sorted {
            ($0.lastOpenedAt ?? $0.importedAt) > ($1.lastOpenedAt ?? $1.importedAt)
        }
    }

    mutating func bookDirectories() throws -> [URL] {
        try loadCatalog().entries.map { bookDirectory($0.id) }
    }

    mutating func importedBook(for wolneLekturyURL: URL) throws -> LibraryBook? {
        try loadCatalog().entries.first { $0.wolneLekturyURL == wolneLekturyURL }
    }

    mutating func resume() throws -> ReadingSession? {
        let catalog = try loadCatalog()
        guard let id = catalog.openBookID else { return nil }
        return try open(id)
    }

    mutating func importBook(from source: URL, wolneLekturyBook: WolneLekturyBook? = nil) throws -> ReadingSession {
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
            try saveCatalog(next)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        let opened = ReadingSession(book: book, entry: entry)
        session = opened
        return opened
    }

    mutating func open(_ id: String) throws -> ReadingSession {
        let next = try loadCatalog()
        guard let index = next.entries.firstIndex(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try openBook(at: index, in: next)
    }

    mutating func closeBook() throws {
        var next = try loadCatalog()
        next.openBookID = nil
        try saveCatalog(next)
        session = nil
    }

    mutating func finish(
        passing sentences: Range<Int>, on date: Date,
        recordPassage: (ArraySlice<String>) throws -> Void
    ) throws -> ReadingSession {
        guard let session,
              let chapterIndex = session.book.chapters.lastIndex(where: { !$0.sentences.isEmpty }) else {
            throw LibraryStoreError.noActiveSession
        }
        let last = session.book.chapters[chapterIndex]
        let position = ReadingPosition(chapter: chapterIndex, sentence: last.sentences.count - 1)
        return try updatePosition(to: position, passing: sentences, on: date, finishing: true, recordPassage: recordPassage)
    }

    mutating func updatePosition(
        to position: ReadingPosition, passing sentences: Range<Int>?,
        on date: Date, finishing: Bool,
        recordPassage: (ArraySlice<String>) throws -> Void
    ) throws -> ReadingSession {
        var next = try loadCatalog()
        guard var opened = session,
              let index = next.entries.firstIndex(where: { $0.id == opened.entry.id }) else {
            throw LibraryStoreError.noActiveSession
        }
        guard opened.book.contains(position) else {
            throw LibraryStoreError.invalidReadingPosition
        }
        if finishing, opened.entry.finishedAt != nil { return opened }
        if !finishing, position == opened.entry.position { return opened }
        let ordinal = opened.book.ordinal(at: position)
        if let sentences, finishing || ordinal > opened.entry.sentenceNumber {
            let chapter = opened.book.chapters[opened.entry.position.chapter]
            guard sentences.contains(opened.entry.position.sentence), sentences.lowerBound >= 0,
                  sentences.upperBound <= chapter.sentences.count else {
                throw LibraryStoreError.invalidSentenceRange
            }
            let last = ReadingPosition(chapter: opened.entry.position.chapter, sentence: sentences.upperBound - 1)
            if finishing {
                guard position == last else { throw LibraryStoreError.invalidSentenceRange }
                opened.entry.finishedAt = date
            } else {
                guard position == opened.book.position(after: last) else { throw LibraryStoreError.invalidSentenceRange }
            }
            try recordPassage(chapter.sentences[sentences])
        }
        opened.entry.position = position
        opened.entry.sentenceNumber = ordinal
        next.entries[index] = opened.entry
        try saveCatalog(next)
        session = opened
        return opened
    }

    mutating func details(for id: String) throws -> BookDetails {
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
        if entry != previous { try saveCatalog(next) }
        let chapter = book.chapters[entry.position.chapter]
        return BookDetails(
            entry: entry, chapterCount: book.chapters.count, chapterTitle: chapter.title,
            chapterSentenceCount: chapter.sentences.count, isbn: book.isbn, language: book.language
        )
    }

    mutating func addMetadata(_ match: BookMetadataLookup.Match, to id: String) throws {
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
        try saveCatalog(next)
        if session?.entry.id == id { session?.entry = next.entries[index] }
    }

    private mutating func openBook(at index: Int, in catalog: Catalog) throws -> ReadingSession {
        var next = catalog
        let book = try readBook(for: &next.entries[index])
        next.entries[index].lastOpenedAt = .now
        next.openBookID = next.entries[index].id
        try saveCatalog(next)
        let opened = ReadingSession(book: book, entry: next.entries[index])
        session = opened
        return opened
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
            throw LibraryStoreError.corruptReadingPosition
        }
        entry.position = position
        return book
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
