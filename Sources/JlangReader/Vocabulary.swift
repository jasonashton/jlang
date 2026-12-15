import Foundation

public struct WordCard: Codable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case unencountered, encountered, ignored, learning, learned

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            switch value {
            case "known": self = .learned
            case "unknown": self = .encountered
            default:
                guard let status = Self(rawValue: value) else {
                    throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown word status: \(value)")
                }
                self = status
            }
        }
    }

    public var meaning: String
    public var status: Status
    public internal(set) var wasLearning: Bool?

    public init(meaning: String = "", status: Status = .unencountered) {
        self.meaning = meaning
        self.status = status
    }
}

public struct ReadingVocabulary: Equatable, Sendable {
    public var card: WordCard
    public let meanings: [DictionaryMeaning]

    public init(card: WordCard, meanings: [DictionaryMeaning]) {
        self.card = card
        self.meanings = meanings
    }

    public var wordGloss: String? {
        guard card.status != .learned, card.status != .ignored else { return nil }
        let saved = card.meaning.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !saved.isEmpty { return saved }
        guard meanings.count == 1, let meaning = meanings.first,
              let gloss = meaning.gloss.split(separator: "\n").first else { return nil }
        return String(gloss)
    }
}

public enum WordForms {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}][\p{L}\p{M}]*(?:['’‑-][\p{L}][\p{L}\p{M}]*)*"#)

    public static func ranges(in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    public static func key(for word: String) -> String {
        word.lowercased(with: Locale(identifier: "pl_PL")).precomposedStringWithCanonicalMapping
    }
}
