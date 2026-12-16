import Foundation
import ImageIO

/// Looks up missing author metadata and cover artwork for imported books via Open Library.
public enum BookMetadataLookup {
    public struct Match: Sendable, Equatable {
        public let author: String?
        public let cover: Data?
        public let source: URL

        public init(author: String?, cover: Data?, source: URL) {
            self.author = author
            self.cover = cover
            self.source = source
        }
    }

    public static func find(
        for entry: LibraryBook, isbn: String?, transport: any DataTransport = URLSession.shared
    ) async throws -> Match? {
        guard !entry.hasCover || entry.author == nil else { return nil }
        let isbn = isbn.flatMap(Self.isbn(from:))
        var editionCover: Data?
        if let isbn, !entry.hasCover {
            editionCover = try await cover(kind: "isbn", id: isbn, transport: transport)
            if let editionCover, entry.author != nil, let source = isbnURL(isbn) {
                return Match(author: nil, cover: editionCover, source: source)
            }
        }

        var query = URLComponents()
        query.scheme = "https"
        query.host = "openlibrary.org"
        query.path = "/search.json"
        query.queryItems = [
            URLQueryItem(name: "fields", value: "key,title,author_name,cover_i"),
            URLQueryItem(name: "limit", value: "8")
        ]
        if let isbn {
            query.queryItems?.append(URLQueryItem(name: "q", value: "isbn:\(isbn)"))
        } else {
            query.queryItems?.append(URLQueryItem(name: "title", value: entry.title))
            if let author = entry.author {
                query.queryItems?.append(URLQueryItem(name: "author", value: author))
            }
        }
        guard let url = query.url, let data = try await fetch(url, transport: transport) else { return nil }
        let results = try JSONDecoder().decode(SearchResponse.self, from: data)
        let candidates = results.docs.filter { document in
            if isbn != nil { return true }
            guard normalized(document.title) == normalized(entry.title) else { return false }
            guard let author = entry.author else { return true }
            return document.authors?.contains { normalizedAuthor($0) == normalizedAuthor(author) } == true
        }

        guard candidates.count == 1, let document = candidates.first,
              document.path.hasPrefix("/works/"),
              let source = workURL(document.path) else {
            if let isbn, let editionCover, let source = isbnURL(isbn) {
                return Match(author: nil, cover: editionCover, source: source)
            }
            return nil
        }
        var image = editionCover
        if !entry.hasCover, image == nil, let coverID = document.cover, coverID > 0 {
            image = try await cover(kind: "id", id: String(coverID), transport: transport)
        }
        let author = document.authors?.first
        guard image != nil || (entry.author == nil && author != nil) else { return nil }
        return Match(author: author, cover: image, source: source)
    }

    static func isbn(from value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = value.replacingOccurrences(of: #"^(urn:isbn:|isbn[: ]+)"#, with: "", options: [.regularExpression, .caseInsensitive])
        let digits = stripped.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        if digits.count == 13, digits.hasPrefix("978") || digits.hasPrefix("979") {
            let numbers = digits.compactMap { Int(String($0)) }
            guard numbers.count == 13 else { return nil }
            let sum = numbers.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
            return sum % 10 == 0 ? digits : nil
        }
        guard digits.count == 10 else { return nil }
        let numbers = digits.enumerated().compactMap { index, character in
            character == "X" && index == 9 ? 10 : Int(String(character))
        }
        guard numbers.count == 10 else { return nil }
        let sum = numbers.enumerated().reduce(0) { $0 + (10 - $1.offset) * $1.element }
        return sum % 11 == 0 ? digits : nil
    }

    private static func isbnURL(_ isbn: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "openlibrary.org"
        components.path = "/isbn/\(isbn)"
        return components.url
    }

    private static func workURL(_ path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "openlibrary.org"
        components.path = path
        return components.url
    }

    private static func cover(kind: String, id: String, transport: any DataTransport) async throws -> Data? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "covers.openlibrary.org"
        components.path = "/b/\(kind)/\(id)-M.jpg"
        components.queryItems = [URLQueryItem(name: "default", value: "false")]
        guard let url = components.url,
              let data = try await fetch(url, transport: transport),
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 1, height > 1 else { return nil }
        return data
    }

    private static func fetch(_ url: URL, transport: any DataTransport) async throws -> Data? {
        let (data, response) = try await transport.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func normalized(_ value: String) -> String {
        value.polishSearchFolded
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    private static func normalizedAuthor(_ value: String) -> String {
        normalized(value).split(separator: " ").sorted().joined(separator: " ")
    }

    private struct SearchResponse: Decodable {
        struct Document: Decodable {
            let path: String
            let title: String
            let authors: [String]?
            let cover: Int?

            enum CodingKeys: String, CodingKey {
                case path = "key"
                case title
                case authors = "author_name"
                case cover = "cover_i"
            }
        }

        let docs: [Document]
    }
}
