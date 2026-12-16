import Foundation

/// Cached count of known vs. total non-ignored word occurrences in a book.
public struct BookVocabularyCoverage: Codable, Equatable, Sendable {
    public let knownWords: Int
    public let totalWords: Int
    public let checkedAt: Date

    public var fraction: Double? {
        totalWords > 0 ? Double(knownWords) / Double(totalWords) : nil
    }

    public static func key(for book: LibraryBook) -> String {
        book.wolneLekturyURL?.absoluteString ?? book.id
    }

    public static func key(for book: WolneLekturyBook) -> String {
        book.url.absoluteString
    }
}
