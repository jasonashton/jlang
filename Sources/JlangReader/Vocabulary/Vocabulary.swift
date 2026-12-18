import Foundation

/// Learner-saved vocabulary state for a single inflected Polish word form.
///
/// Status `.learned` represents a Known word in the UI. When `wasLearning == true`, the learner
/// studied the word as `.learning` before marking it Known (shown with a dotted underline on the
/// reading page); otherwise it was marked Known directly and renders unmarked.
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

/// The book and sentence where the learner first marked a word form as Learning.
public struct VocabularySource: Codable, Equatable, Sendable {
    public let bookTitle: String
    public let sentence: String

    public init(bookTitle: String, sentence: String) {
        self.bookTitle = bookTitle
        self.sentence = sentence
    }
}

/// A saved single-word vocabulary entry returned for browsing and editing.
public struct SavedVocabularyEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let card: WordCard
    public let source: VocabularySource?
    public let knownOrigin: KnownOrigin?

    /// Records how a Known word first became Known: directly (`alreadyKnown`) or after studying (`learnedThroughStudy`).
    public enum KnownOrigin: String, Codable, Sendable {
        case alreadyKnown
        case learnedThroughStudy
        case unrecorded
    }
}

/// Frequency metrics combining reader encounters, imported library counts, and Polish fiction rates.
public struct VocabularyFrequency: Equatable, Sendable {
    public let seen: Int
    public let libraryOccurrences: Int
    public let books: Int
    public let fictionPerMillion: Double?

    public var importance: Double {
        2 * log1p(Double(seen)) + log1p(Double(libraryOccurrences))
            + 0.25 * log1p(fictionPerMillion ?? 0)
    }
}

/// Combines a learner's `WordCard` with bundled dictionary entries to resolve inline word glosses.
public struct ReadingVocabulary: Equatable, Sendable {
    public var card: WordCard
    public let meanings: [DictionaryMeaning]

    public init(card: WordCard, meanings: [DictionaryMeaning]) {
        self.card = card
        self.meanings = meanings
    }

    public func wordGloss(
        in sentence: String, words: [Range<String.Index>], at index: Int, alignedGloss: String? = nil
    ) -> String? {
        resolvedGloss(in: sentence, words: words, at: index, alignedGloss: alignedGloss)?.text
    }

    public func resolvedGloss(
        in sentence: String, words: [Range<String.Index>], at index: Int, alignedGloss: String? = nil
    ) -> (text: String, source: String)? {
        let reflexive = [index - 1, index + 1].contains { neighbor in
            guard words.indices.contains(neighbor), sentence[words[neighbor]].lowercased() == "się" else {
                return false
            }
            let left = words[min(neighbor, index)]
            let right = words[max(neighbor, index)]
            return sentence[left.upperBound..<right.lowerBound].allSatisfy(\.isWhitespace)
        }
        return resolvedGloss(for: String(sentence[words[index]]), hasAdjacentReflexivePronoun: reflexive,
                         alignedGloss: alignedGloss)
    }

    public func wordGloss(
        for form: String, hasAdjacentReflexivePronoun: Bool = false, alignedGloss: String? = nil
    ) -> String? {
        resolvedGloss(for: form, hasAdjacentReflexivePronoun: hasAdjacentReflexivePronoun,
                      alignedGloss: alignedGloss)?.text
    }

    private func resolvedGloss(
        for form: String, hasAdjacentReflexivePronoun: Bool, alignedGloss: String?
    ) -> (text: String, source: String)? {
        let aligned = alignedGloss.map { ($0, "context") }
        guard card.status != .learned, card.status != .ignored else { return nil }
        let saved = card.meaning.split(whereSeparator: \.isNewline).first.map { String($0).collapsedWhitespace } ?? ""
        if !saved.isEmpty { return (saved, "saved") }
        guard !meanings.isEmpty, meanings.allSatisfy(\.allowsInlineGloss) else { return aligned }

        let commonWords = meanings.filter { $0.partOfSpeech != "name" }
        let entries = form.first?.isLowercase == true && !commonWords.isEmpty ? commonWords : meanings
        if hasAdjacentReflexivePronoun {
            let reflexive = Set(entries.compactMap { entry in
                entry.reflexiveGloss.flatMap { Self.shortGloss($0[...], partOfSpeech: entry.partOfSpeech) }
            })
            if !reflexive.isEmpty { return reflexive.count == 1 ? reflexive.first.map { ($0, "dictionary") } : aligned }
        }
        // The dictionary also indexes adverbs under their related adjectives.
        // Use the standalone adverb when only adjective forms compete with it.
        let key = WordForms.key(for: form)
        if entries.count > 1, let adverb = entries.first(where: { $0.partOfSpeech == "adv" }),
           entries.allSatisfy({
               $0.id == adverb.id || ($0.partOfSpeech == "adj" && WordForms.key(for: $0.headword) != key)
           }),
           adverb.headword.compare(form, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
           let gloss = Self.firstGloss(adverb) {
            return (gloss, "dictionary")
        }
        let candidates = Set(entries.compactMap(Self.firstGloss))
        if candidates.count == 1 { return candidates.first.map { ($0, "dictionary") } }
        if let aligned { return aligned }
        return PolishFictionFrequency.likelyEntry(entries, spelling: key).flatMap(Self.firstGloss).map { ($0, "frequency") }
    }

    func uniqueTranslation(in words: Set<String>) -> String? {
        var matches = Set<String>()
        for entry in meanings where entry.partOfSpeech != "name" {
            for sense in entry.gloss.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == ";" }) {
                guard let gloss = Self.shortGloss(sense, partOfSpeech: entry.partOfSpeech)?.lowercased(),
                      gloss.count >= 4, words.contains(gloss) else { continue }
                matches.insert(gloss)
                if matches.count > 1 { return nil }
            }
        }
        return matches.first
    }

    private static func firstGloss(_ entry: DictionaryMeaning) -> String? {
        entry.gloss.split(separator: "\n").first.flatMap { shortGloss($0, partOfSpeech: entry.partOfSpeech) }
    }

    private static func shortGloss(_ sense: Substring, partOfSpeech: String) -> String? {
        sense.split(separator: ";").lazy.compactMap { alternatives -> String? in
            let gloss = alternatives.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)
            guard DictionaryMeaning.isUsableGloss(gloss) else {
                return nil
            }
            if partOfSpeech == "pron", gloss.hasSuffix(" pronoun") { return nil }
            return partOfSpeech == "verb" && gloss.hasPrefix("to ") ? String(gloss.dropFirst(3)) : gloss
        }.first
    }
}

/// Tokenization, normalization, and Polish morphological lookup helpers for word forms.
public enum WordForms {
    private static let pattern = try! NSRegularExpression(pattern: #"[\p{L}][\p{L}\p{M}]*(?:['’‑-][\p{L}][\p{L}\p{M}]*)*"#)
    private static let polish = Locale(identifier: "pl_PL")

    public static func ranges(in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    public static func key(for word: String) -> String {
        word.lowercased(with: polish).precomposedStringWithCanonicalMapping
    }

    @discardableResult
    static func count(in text: String, into counts: inout [String: Int]) -> Int {
        let ranges = ranges(in: text)
        for range in ranges {
            counts[key(for: String(text[range])), default: 0] += 1
        }
        return ranges.count
    }

    // Active adjectival participles use the same stem as the third-person plural.
    static func activeParticipleLookup(for spelling: String) -> String? {
        let endings = ["ącego", "ącemu", "ących", "ącymi", "ącej", "ącym", "ący", "ąca", "ące", "ącą"]
        guard let ending = endings.first(where: { spelling.hasSuffix($0) }), spelling.count > ending.count else {
            return nil
        }
        return spelling.dropLast(ending.count) + "ą"
    }
}

struct StoredWordCard: Codable {
    struct Milestones: Codable {
        var added: Int?
        var learned: Int?
        var known: Int?
    }

    private enum CodingKeys: String, CodingKey {
        case milestones, uneditedLingQImport, source, knownOrigin, lingQHasExplicitStatus
    }

    // A zero day preserves an existing milestone whose date is unknown.
    private static let undated = 0

    private(set) var card: WordCard
    private(set) var milestones = Milestones()
    private(set) var uneditedLingQImport = false
    private var lingQHasExplicitStatus = false
    private(set) var knownOrigin: SavedVocabularyEntry.KnownOrigin?
    var source: VocabularySource?

    init(card: WordCard) {
        self.card = card
        if Self.isSavedForStudy(card) || card.wasLearning == true { milestones.added = Self.undated }
        if card.status == .learned {
            knownOrigin = .unrecorded
            milestones.known = Self.undated
            if milestones.added != nil { milestones.learned = Self.undated }
        }
    }

    init(from decoder: Decoder) throws {
        self.init(card: try WordCard(from: decoder))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        milestones = try container.decodeIfPresent(Milestones.self, forKey: .milestones) ?? milestones
        uneditedLingQImport = try container.decodeIfPresent(Bool.self, forKey: .uneditedLingQImport) ?? false
        lingQHasExplicitStatus = try container.decodeIfPresent(Bool.self, forKey: .lingQHasExplicitStatus) ?? false
        source = try container.decodeIfPresent(VocabularySource.self, forKey: .source)
        knownOrigin = try container.decodeIfPresent(SavedVocabularyEntry.KnownOrigin.self, forKey: .knownOrigin)
        if knownOrigin == nil, let day = milestones.known {
            if day == Self.undated || uneditedLingQImport {
                knownOrigin = .unrecorded
            } else if card.wasLearning == true, milestones.learned == day {
                // Older milestones only record dates, so they can't order changes made on the same day.
                knownOrigin = milestones.added == day ? .unrecorded : .learnedThroughStudy
            } else {
                knownOrigin = .alreadyKnown
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        try card.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(milestones, forKey: .milestones)
        if uneditedLingQImport { try container.encode(true, forKey: .uneditedLingQImport) }
        if lingQHasExplicitStatus { try container.encode(true, forKey: .lingQHasExplicitStatus) }
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(knownOrigin, forKey: .knownOrigin)
    }

    mutating func update(_ next: WordCard, on day: Int) {
        let hadBeenAdded = milestones.added != nil
        if !hadBeenAdded, Self.isSavedForStudy(next) { milestones.added = day }
        if next.status == .learned, card.status != .learned {
            if milestones.known == nil {
                milestones.known = day
                knownOrigin = next.wasLearning == true ? .learnedThroughStudy : .alreadyKnown
            }
            if milestones.learned == nil, next.wasLearning == true { milestones.learned = day }
        }
        card = next
        uneditedLingQImport = false
        lingQHasExplicitStatus = false
    }

    init(lingQ entry: LingQImport.Entry) {
        card = entry.card
        uneditedLingQImport = true
        lingQHasExplicitStatus = entry.status.isExplicit
        knownOrigin = entry.knownOrigin
        if card.wasLearning == true { milestones.added = Self.undated }
        if entry.known { milestones.known = Self.undated }
        if knownOrigin == .learnedThroughStudy { milestones.learned = Self.undated }
    }

    mutating func mergeLingQ(_ entry: LingQImport.Entry) -> Bool {
        var imported = Self(lingQ: entry)
        if uneditedLingQImport, entry.status.isExplicit {
            if !card.meaning.isEmpty { imported.card.meaning = card.meaning }
            imported.source = source
            guard imported.card != card || imported.knownOrigin != knownOrigin || !lingQHasExplicitStatus else {
                return false
            }
            self = imported
            return true
        }

        var merged = card
        let unmarked = card.status == .unencountered || card.status == .encountered
        let acceptsStatus = unmarked || (uneditedLingQImport && !lingQHasExplicitStatus && entry.known)
        if acceptsStatus {
            merged.status = imported.card.status
            if imported.card.wasLearning == true { merged.wasLearning = true }
        }
        if merged.meaning.isEmpty { merged.meaning = imported.card.meaning }
        guard merged != card else { return false }

        if acceptsStatus {
            milestones.added = milestones.added ?? imported.milestones.added
            milestones.learned = milestones.learned ?? imported.milestones.learned
            if milestones.known == nil {
                milestones.known = imported.milestones.known
                knownOrigin = imported.knownOrigin
            }
        }
        card = merged
        return true
    }

    private static func isSavedForStudy(_ card: WordCard) -> Bool {
        card.status == .learning
            || (card.status != .ignored && !card.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
