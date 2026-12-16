import Foundation

/// Owns saved vocabulary cards (`word-cards.json`), imported phrases, and LingQ merges.
struct VocabularyStore {
    private var file: JSONFileStore<[String: StoredWordCard]>

    init(directory: URL) {
        self.file = JSONFileStore(url: directory.appendingPathComponent("word-cards.json"))
    }

    mutating func loadCards() throws -> [String: StoredWordCard] {
        try file.load(default: { [:] })
    }

    mutating func wordCards(
        forSpellings spellings: Set<String>,
        isEncountered: (String) -> Bool
    ) throws -> [String: WordCard] {
        let cards = try loadCards()
        return Dictionary(uniqueKeysWithValues: spellings.map { spelling in
            var card = cards[spelling]?.card ?? WordCard()
            if card.status == .unencountered, isEncountered(spelling) {
                card.status = .encountered
            }
            return (spelling, card)
        })
    }

    mutating func savedVocabulary() throws -> [SavedVocabularyEntry] {
        let polish = Locale(identifier: "pl_PL")
        return try loadCards().compactMap { spelling, record -> SavedVocabularyEntry? in
            guard !spelling.contains(" ") else { return nil }
            return SavedVocabularyEntry(id: spelling, card: record.card, source: record.source,
                                        knownOrigin: record.knownOrigin)
        }.sorted { $0.id.compare($1.id, locale: polish) == .orderedAscending }
    }

    mutating func saveEntry(
        _ card: WordCard, for word: String, source: VocabularySource?, studyDay: Int
    ) throws -> SavedVocabularyEntry {
        var next = try loadCards()
        let spelling = WordForms.key(for: word)
        var record = next[spelling] ?? StoredWordCard(card: WordCard())
        let previous = record.card
        var saved = card
        if previous.wasLearning == true || previous.status == .learning || card.status == .learning {
            saved.wasLearning = true
        }
        record.update(saved, on: studyDay)
        if saved.status == .learning, record.source == nil { record.source = source }
        next[spelling] = record
        try file.save(next)
        return SavedVocabularyEntry(id: spelling, card: saved, source: record.source,
                                    knownOrigin: record.knownOrigin)
    }

    mutating func mergeLingQ(_ source: LingQImport, save: Bool) throws -> LingQImportSummary {
        var next = try loadCards()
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
        if save, result.new + result.updated > 0 { try file.save(next) }
        return result
    }

    mutating func importedPhrases() throws -> [ImportedPhrase] {
        try loadCards().compactMap { spelling, record in
            spelling.contains(" ") ? ImportedPhrase(id: spelling, card: record.card) : nil
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}
