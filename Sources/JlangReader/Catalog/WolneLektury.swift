import Foundation

/// A parent-book catalog entry returned by the Wolne Lektury API.
public struct WolneLekturyBook: Decodable, Hashable, Identifiable, Sendable {
    public var id: String { slug }
    public let slug: String
    public let title: String
    public let author: String
    public let genre: String
    public let epoch: String?
    public let kind: String?
    public let hasAudio: Bool?
    public let url: URL
    public let href: URL
    private let simpleThumb: String?

    enum CodingKeys: String, CodingKey {
        case slug, title, author, genre, epoch, kind, url, href
        case hasAudio = "has_audio"
        case simpleThumb = "simple_thumb"
    }

    public var thumbnailURL: URL? {
        guard let simpleThumb, !simpleThumb.isEmpty else { return nil }
        return URL(string: simpleThumb, relativeTo: WolneLektury.mediaURL)?.absoluteURL
    }

    public var difficulty: WolneLekturyDifficulty {
        let genres = Self.tags(in: genre)
        let epochs = Self.tags(in: epoch)
        if !epochs.isDisjoint(with: ["Średniowiecze", "Renesans", "Barok", "Oświecenie"]) {
            return .challenging
        }
        if !genres.isDisjoint(with: ["Baśń", "Bajka", "Bajka ludowa", "powieść dla dzieci i młodzieży"]) {
            return .easier
        }
        if kind == "Liryka" || kind == "Dramat" ||
            !genres.isDisjoint(with: ["Epos", "Rozprawa", "Traktat", "Praca naukowa", "Powieść poetycka"]) {
            return .challenging
        }
        if !genres.isDisjoint(with: ["Opowiadanie", "Nowela", "Powieść", "powieść obyczajowa",
                                    "powieść przygodowa", "powieść kryminalna", "Reportaż", "Pamiętnik"]) {
            return .moderate
        }
        return .unrated
    }

    fileprivate static func tags(in field: String?) -> Set<String> {
        guard let field else { return [] }
        return Set(field.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "nie dotyczy" })
    }
}

public enum WolneLekturyDifficulty: String, CaseIterable, Sendable {
    case easier = "Easier"
    case moderate = "Moderate"
    case challenging = "Challenging"
    case unrated = "Unrated"
}

public struct WolneLekturyFilters: Equatable, Sendable {
    public var genre: String?
    public var epoch: String?
    public var kind: String?
    public var difficulty: WolneLekturyDifficulty?
    public var hasAudio = false

    public init() {}

    public var count: Int {
        [genre != nil, epoch != nil, kind != nil, difficulty != nil, hasAudio].filter { $0 }.count
    }
}

public enum WolneLekturySort: String, CaseIterable, Sendable {
    case catalogOrder, mostKnown, leastKnown

    public func ordered(
        _ books: [WolneLekturyBook], coverage: [String: BookVocabularyCoverage]
    ) -> [WolneLekturyBook] {
        guard self != .catalogOrder, !coverage.isEmpty else { return books }
        let scored = books.map { book in
            (book: book, fraction: coverage[BookVocabularyCoverage.key(for: book)]?.fraction)
        }
        return scored.sorted { lhs, rhs in
            switch (lhs.fraction, rhs.fraction) {
            case let (left?, right?): self == .mostKnown ? left > right : left < right
            case (_?, nil): true
            default: false
            }
        }.map(\.book)
    }
}

/// Searchable, pre-indexed snapshot of the Wolne Lektury Polish book catalog.
public struct WolneLekturyCatalog: Sendable {
    private struct IndexedBook: Sendable {
        let book: WolneLekturyBook
        let key: String
        let genres: Set<String>
        let epochs: Set<String>
        let difficulty: WolneLekturyDifficulty
    }

    public let books: [WolneLekturyBook]
    public let genres: [String]
    public let epochs: [String]
    public let kinds: [String]
    private let searchIndex: [IndexedBook]

    init(books: [WolneLekturyBook]) {
        self.books = books
        searchIndex = books.map { book in
            IndexedBook(book: book, key: Self.searchKey("\(book.title) \(book.author) \(book.genre)"),
                        genres: WolneLekturyBook.tags(in: book.genre), epochs: WolneLekturyBook.tags(in: book.epoch),
                        difficulty: book.difficulty)
        }
        genres = Self.sortedTags(searchIndex.flatMap(\.genres))
        epochs = Self.sortedTags(searchIndex.flatMap(\.epochs))
        kinds = Self.sortedTags(books.compactMap(\.kind).filter { !$0.isEmpty })
    }

    public func matching(_ query: String, filters: WolneLekturyFilters = .init()) -> [WolneLekturyBook] {
        let terms = Self.searchKey(query).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty || filters.count > 0 else { return books }
        return searchIndex.compactMap { entry in
            if let genre = filters.genre, !entry.genres.contains(genre) { return nil }
            if let epoch = filters.epoch, !entry.epochs.contains(epoch) { return nil }
            if let kind = filters.kind, entry.book.kind != kind { return nil }
            if let difficulty = filters.difficulty, entry.difficulty != difficulty { return nil }
            if filters.hasAudio, entry.book.hasAudio != true { return nil }
            return terms.allSatisfy { entry.key.contains($0) } ? entry.book : nil
        }
    }

    private static func sortedTags(_ values: [String]) -> [String] {
        let polish = Locale(identifier: "pl")
        return Set(values).sorted { $0.compare($1, options: .caseInsensitive, locale: polish) == .orderedAscending }
    }

    private static func searchKey(_ text: String) -> String {
        text.polishSearchFolded
    }
}

/// Client for browsing the Wolne Lektury catalog, scraping book abstracts, and downloading EPUBs.
public enum WolneLektury {
    private static let catalogURL = URL(string: "https://wolnelektury.pl/api/parent_books/")!
    fileprivate static let mediaURL = URL(string: "https://wolnelektury.pl/media/")!

    private struct Edition: Decodable {
        let epub: URL?
    }

    public static func catalog(transport: any DataTransport = URLSession.shared) async throws -> WolneLekturyCatalog {
        let data = try await data(at: catalogURL, transport: transport)
        let books = try JSONDecoder().decode([WolneLekturyBook].self, from: data)
        return WolneLekturyCatalog(books: books)
    }

    public static func description(at url: URL, transport: any DataTransport = URLSession.shared) async throws -> [String] {
        let html = String(decoding: try await data(at: url, transport: transport), as: UTF8.self)
        return descriptionParagraphs(in: html)
    }

    static func descriptionParagraphs(in html: String) -> [String] {
        // The book page puts its editorial abstract before the table of contents.
        let heading = #/<div\b[^>]*\bclass=["'][^"']*\babstract\b[^"']*["'][^>]*>/#
        guard let opening = html.firstMatch(of: heading) else { return [] }
        let afterHeading = html[opening.range.upperBound...]
        let end = afterHeading.firstMatch(of: #/<\/?div\b/#)?.range.lowerBound ?? afterHeading.endIndex
        let abstract = afterHeading[..<end]
        return abstract.matches(of: #/(?s)<p\b[^>]*>(.*?)<\/p>/#).compactMap { match in
            let paragraph = match.1.replacingOccurrences(of: "&nbsp;", with: "&#160;")
            let reader = WolneLekturyParagraph()
            let parser = XMLParser(data: Data("<p>\(paragraph)</p>".utf8))
            parser.delegate = reader
            guard parser.parse() else { return nil }
            let text = reader.text.collapsedWhitespace
            return text.isEmpty ? nil : text
        }
    }

    /// The caller owns the downloaded temporary file and should remove it after importing.
    public static func downloadEPUB(
        for book: WolneLekturyBook, transport: any DataTransport = URLSession.shared
    ) async throws -> URL {
        let data = try await data(at: book.href, transport: transport)
        let edition = try JSONDecoder().decode(Edition.self, from: data)
        guard let epub = edition.epub else { throw CatalogError.unavailableEPUB }
        let (file, response) = try await transport.download(from: epub)
        do {
            try validate(response)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func data(at url: URL, transport: any DataTransport) async throws -> Data {
        let (data, response) = try await transport.data(for: URLRequest(url: url))
        try validate(response)
        return data
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw CatalogError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return
        case 429, 500..<600: throw CatalogError.serviceUnavailable
        default: throw CatalogError.invalidResponse
        }
    }

    public enum CatalogError: LocalizedError {
        case unavailableEPUB
        case invalidResponse
        case serviceUnavailable

        public var errorDescription: String? {
            switch self {
            case .unavailableEPUB: "Wolne Lektury doesn’t offer this title as an EPUB."
            case .invalidResponse: "Wolne Lektury couldn’t complete the request. Try again in a moment."
            case .serviceUnavailable: "Wolne Lektury is temporarily unavailable. Try again later."
            }
        }
    }
}

private final class WolneLekturyParagraph: NSObject, XMLParserDelegate {
    var text = ""

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }
}
