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
        let saved = card.meaning.split(whereSeparator: \.isNewline).first?
            .split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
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

struct StoredWordCard: Codable {
    struct Milestones: Codable {
        var added: Int?
        var learned: Int?
        var known: Int?
    }

    private enum CodingKeys: String, CodingKey { case milestones, uneditedLingQImport }

    // A zero day preserves an existing milestone whose date is unknown.
    private static let undated = 0

    private(set) var card: WordCard
    private(set) var milestones = Milestones()
    private(set) var uneditedLingQImport = false

    init(card: WordCard) {
        self.card = card
        if Self.isSavedForStudy(card) || card.wasLearning == true { milestones.added = Self.undated }
        if card.status == .learned {
            milestones.known = Self.undated
            if milestones.added != nil { milestones.learned = Self.undated }
        }
    }

    init(from decoder: Decoder) throws {
        self.init(card: try WordCard(from: decoder))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        milestones = try container.decodeIfPresent(Milestones.self, forKey: .milestones) ?? milestones
        uneditedLingQImport = try container.decodeIfPresent(Bool.self, forKey: .uneditedLingQImport) ?? false
    }

    func encode(to encoder: Encoder) throws {
        try card.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(milestones, forKey: .milestones)
        if uneditedLingQImport { try container.encode(true, forKey: .uneditedLingQImport) }
    }

    mutating func update(_ next: WordCard, on day: Int) {
        let hadBeenAdded = milestones.added != nil
        if !hadBeenAdded, Self.isSavedForStudy(next) { milestones.added = day }
        if next.status == .learned, card.status != .learned {
            if milestones.known == nil { milestones.known = day }
            if milestones.learned == nil, hadBeenAdded { milestones.learned = day }
        }
        card = next
        uneditedLingQImport = false
    }

    init(lingQ card: WordCard) {
        self.init(card: card)
        uneditedLingQImport = true
    }

    mutating func mergeLingQ(_ incoming: WordCard) -> Bool {
        var merged = card
        let unmarked = card.status == .unencountered || card.status == .encountered
        if unmarked || (uneditedLingQImport && incoming.status == .learned) {
            merged.status = incoming.status
        }
        if merged.meaning.isEmpty { merged.meaning = incoming.meaning }
        if (unmarked || uneditedLingQImport), incoming.wasLearning == true { merged.wasLearning = true }
        guard merged != card else { return false }

        let historical = StoredWordCard(card: merged).milestones
        milestones.added = milestones.added ?? historical.added
        milestones.learned = milestones.learned ?? historical.learned
        milestones.known = milestones.known ?? historical.known
        card = merged
        return true
    }

    private static func isSavedForStudy(_ card: WordCard) -> Bool {
        card.status == .learning
            || (card.status != .ignored && !card.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
