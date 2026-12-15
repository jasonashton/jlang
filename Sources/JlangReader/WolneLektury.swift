import Foundation

public struct WolneLekturyBook: Decodable, Hashable, Identifiable, Sendable {
    public var id: String { slug }
    public let slug: String
    public let title: String
    public let author: String
    public let genre: String
    public let url: URL
    public let href: URL
    private let simpleThumb: String?

    enum CodingKeys: String, CodingKey {
        case slug, title, author, genre, url, href
        case simpleThumb = "simple_thumb"
    }

    public var thumbnailURL: URL? {
        guard let simpleThumb, !simpleThumb.isEmpty else { return nil }
        return URL(string: simpleThumb, relativeTo: WolneLektury.mediaURL)?.absoluteURL
    }
}

public struct WolneLekturyCatalog: Sendable {
    public let books: [WolneLekturyBook]
    private let searchIndex: [String]

    init(books: [WolneLekturyBook]) {
        self.books = books
        searchIndex = books.map { Self.searchKey("\($0.title) \($0.author) \($0.genre)") }
    }

    public func matching(_ query: String) -> [WolneLekturyBook] {
        let terms = Self.searchKey(query).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return books }
        return zip(books, searchIndex).compactMap { book, key in
            terms.allSatisfy { key.contains($0) } ? book : nil
        }
    }

    private static func searchKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pl"))
            .replacingOccurrences(of: "ł", with: "l")
    }
}

public enum WolneLektury {
    private static let catalogURL = URL(string: "https://wolnelektury.pl/api/parent_books/")!
    fileprivate static let mediaURL = URL(string: "https://wolnelektury.pl/media/")!

    private struct Edition: Decodable {
        let epub: URL?
    }

    public static func catalog() async throws -> WolneLekturyCatalog {
        let data = try await json(at: catalogURL)
        let books = try JSONDecoder().decode([WolneLekturyBook].self, from: data)
        return WolneLekturyCatalog(books: books)
    }

    /// The caller owns the downloaded temporary file and should remove it after importing.
    public static func downloadEPUB(for book: WolneLekturyBook) async throws -> URL {
        let data = try await json(at: book.href)
        let edition = try JSONDecoder().decode(Edition.self, from: data)
        guard let epub = edition.epub else { throw CatalogError.unavailableEPUB }
        let (file, response) = try await URLSession.shared.download(from: epub)
        do {
            try validate(response)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func json(at url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try validate(response)
        return data
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.invalidResponse
        }
    }

    private enum CatalogError: LocalizedError {
        case unavailableEPUB
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .unavailableEPUB: "Wolne Lektury doesn’t offer this title as an EPUB."
            case .invalidResponse: "Wolne Lektury couldn’t complete the request. Try again in a moment."
            }
        }
    }
}
