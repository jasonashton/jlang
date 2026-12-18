import Foundation

/// A bundled Polish–English dictionary entry matched to a word form.
public struct DictionaryMeaning: Identifiable, Equatable, Sendable {
    public let id: Int
    public let headword: String
    public let partOfSpeech: String
    public let gloss: String
    let reflexiveGloss: String?
    let allowsInlineGloss: Bool

    /// Link to the Polish section of English Wiktionary for this entry's headword.
    public var wiktionaryURL: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "en.wiktionary.org"
        components.path = "/wiki/\(headword)"
        components.fragment = "Polish"
        return components.url
    }

    /// Returns gloss lines suitable for standalone display or review, excluding cross-reference stubs.
    var usableGlossLines: [String] {
        gloss.split(whereSeparator: \.isNewline).compactMap { line in
            let meaning = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isUsableGloss(meaning) else { return nil }
            return meaning
        }
    }

    static func isUsableGloss(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("synonym of ") && !value.hasPrefix("alternative form of ")
    }

    public var partOfSpeechLabel: String {
        switch partOfSpeech {
        case "adj": "Adjective"
        case "adv": "Adverb"
        case "conj": "Conjunction"
        case "intj": "Interjection"
        case "num": "Numeral"
        case "prep": "Preposition"
        case "pron": "Pronoun"
        case "name": "Proper name"
        default: partOfSpeech.capitalized
        }
    }
}

/// Offline Polish dictionary and grammatical inflection lookup backed by bundled SQLite indices.
public enum PolishDictionary {
    private static let dictionaryDB = SQLiteDatabase.bundled(resource: "Polish")
    private static let grammarDB = SQLiteDatabase.bundled(resource: "PolishGrammar")

    // Unlike gloss lookup, include all matching entries from both spelling indexes.
    // Never choose a parse from the spelling alone or export entry IDs or lemmas.
    struct Analysis {
        let cues: [String]
        let tags: [String]
        let families: [String]
    }

    static func grammarCandidates(for spellings: Set<String>, salt: UUID) -> [String: Analysis]? {
        guard let dictionaryDB, let grammarDB else { return nil }
        do {
            let entries = try dictionaryDB.read { connection in
                let query = try connection.prepare("""
                    SELECT entries.id, entries.headword, entries.part FROM entries JOIN (
                        SELECT entry_id FROM forms WHERE spelling = ?1
                        UNION SELECT entry_id FROM sgjp_forms WHERE spelling = ?1
                    ) AS matches ON matches.entry_id = entries.id
                    """)
                var ids: [String: [(Int64, String)]] = [:]
                for spelling in spellings {
                    query.reset()
                    try query.bind(spelling, at: 1)
                    while query.step() {
                        guard let lemma = query.string(at: 1), let part = query.string(at: 2) else { continue }
                        ids[spelling, default: []].append((Int64(query.int(at: 0)), "family/\(part)/\(lemma)"))
                    }
                }
                return ids
            }
            return try grammarDB.read { connection in
                let query = try connection.prepare("""
                    SELECT tags.value FROM analyses JOIN tags ON tags.id = analyses.tag_id
                    WHERE analyses.entry_id = ? AND analyses.spelling = ?
                    """)
                var results: [String: Analysis] = [:]
                for spelling in spellings {
                    var candidates = Set<String>(), tags = Set<String>()
                    let matches = entries[spelling] ?? []
                    for (id, _) in matches {
                        query.reset()
                        try query.bind(id, at: 1)
                        try query.bind(spelling, at: 2)
                        while query.step() {
                            if let tag = query.string(at: 0) {
                                tags.insert(tag)
                                candidates.formUnion(grammarCues(tag))
                            }
                        }
                    }
                    let keys = Set(matches.map { LearningEvent.key($0.1, salt: salt) })
                    results[spelling] = Analysis(cues: candidates.sorted(), tags: tags.sorted(), families: keys.sorted())
                }
                return results
            }
        } catch { return nil }
    }

    private static func grammarCues(_ tag: String) -> [String] {
        let fields = tag.split(separator: ":")
        let part: String
        switch fields.first {
        case "subst", "depr": part = "noun"
        case "ppron3": part = "third"
        case "ppron12", "siebie": part = "pronoun"
        case "fin", "praet", "bedzie", "impt", "imps": return ["verb"]
        default: return ["other"]
        }
        let cases = fields.dropFirst().flatMap { $0.split(separator: ".") }
            .filter { ["nom", "gen", "dat", "acc", "inst", "loc", "voc"].contains($0) }
        return cases.isEmpty ? [part] : cases.map { part + "." + $0 }
    }

    public static func inflections(for spelling: String, entry: DictionaryMeaning) -> [String] {
        guard let grammarDB else { return [] }
        let sql = """
            SELECT tags.value FROM analyses JOIN tags ON tags.id = analyses.tag_id
            WHERE analyses.entry_id = ? AND analyses.spelling = ? ORDER BY tags.value
            """
        return (try? grammarDB.read { connection in
            let statement = try connection.prepare(sql)
            try statement.bind(Int64(entry.id), at: 1)
            try statement.bind(WordForms.key(for: spelling), at: 2)
            var forms: [String] = []
            while statement.step() {
                guard let raw = statement.string(at: 0),
                      let form = describeInflection(raw), !forms.contains(form) else { continue }
                forms.append(form)
            }
            return forms
        }) ?? []
    }

    private static func describeInflection(_ tag: String) -> String? {
        let fields = tag.split(separator: ":")
        let labels: [Substring: String] = [
            "sg": "singular", "pl": "plural", "pri": "first person", "sec": "second person",
            "ter": "third person", "nom": "nominative", "gen": "genitive", "dat": "dative",
            "acc": "accusative", "inst": "instrumental", "loc": "locative", "voc": "vocative",
            "m1": "masculine personal", "m2": "masculine animate", "m3": "masculine inanimate",
            "f": "feminine", "n": "neuter", "n1": "neuter", "n2": "neuter",
            "perf": "perfective", "imperf": "imperfective", "comp": "comparative", "sup": "superlative"
        ]
        let form: String?
        switch fields.first {
        case "fin": form = fields.contains("perf") ? "future tense" : fields.contains("imperf") ? "present tense" : nil
        case "bedzie": form = "future form of być"
        case "praet": form = "past tense form"
        case "impt": form = "imperative"
        case "imps": form = "impersonal past"
        case "inf": form = "infinitive"
        case "pact": form = "active adjectival participle"
        case "ppas": form = "passive adjectival participle"
        case "pcon": form = "contemporaneous adverbial participle"
        case "pant": form = "anterior adverbial participle"
        case "ger": form = "verbal noun"
        default: form = nil
        }
        // Dots mark alternatives within one grammatical category.
        let categories = fields.dropFirst().compactMap { field -> String? in
            var values: [String] = []
            for key in field.split(separator: ".") {
                if let value = labels[key], !values.contains(value) { values.append(value) }
            }
            return values.isEmpty ? nil : values.joined(separator: " / ")
        }
        let description = [form].compactMap { $0 } + categories
        guard let first = description.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + description.dropFirst()).joined(separator: " · ")
    }

    public static func meanings(for word: String) -> [DictionaryMeaning] {
        let spelling = WordForms.key(for: word)
        return meanings(forSpellings: [spelling])[spelling] ?? []
    }

    public static func meanings(forSpellings spellings: Set<String>) -> [String: [DictionaryMeaning]] {
        guard !spellings.isEmpty, let dictionaryDB else { return [:] }
        return (try? dictionaryDB.read { connection in
            func prepareLookup(table: String, inlineColumn: String) throws -> SQLiteDatabase.Statement {
                let sql = """
                    SELECT entries.id, entries.headword, entries.part, entries.gloss, entries.reflexive_gloss, \(inlineColumn)
                    FROM \(table) AS forms JOIN entries ON entries.id = forms.entry_id
                    WHERE forms.spelling = ?
                    ORDER BY (entries.headword = forms.spelling) DESC, entries.id
                    LIMIT 3
                    """
                return try connection.prepare(sql)
            }

            let primary = try prepareLookup(table: "forms", inlineColumn: "1")
            let fallback = try? prepareLookup(table: "sgjp_forms", inlineColumn: "forms.allows_inline")

            func lookup(_ spelling: String, using statement: SQLiteDatabase.Statement) -> [DictionaryMeaning] {
                statement.reset()
                guard (try? statement.bind(spelling, at: 1)) != nil else { return [] }
                var matches: [DictionaryMeaning] = []
                while statement.step() {
                    guard let headword = statement.string(at: 1),
                          let part = statement.string(at: 2),
                          let gloss = statement.string(at: 3) else { continue }
                    matches.append(DictionaryMeaning(
                        id: statement.int(at: 0),
                        headword: headword,
                        partOfSpeech: part,
                        gloss: gloss,
                        reflexiveGloss: statement.string(at: 4),
                        allowsInlineGloss: statement.bool(at: 5)
                    ))
                }
                return matches
            }

            var results: [String: [DictionaryMeaning]] = [:]
            for spelling in spellings.sorted() {
                var matches = lookup(spelling, using: primary)
                if matches.isEmpty, let plural = WordForms.activeParticipleLookup(for: spelling) {
                    matches = lookup(plural, using: primary).filter { $0.partOfSpeech == "verb" }
                }
                if matches.isEmpty, let fallback {
                    matches = lookup(spelling, using: fallback)
                }
                results[spelling] = matches
            }
            return results
        }) ?? [:]
    }

    public static func relatedSpellings(
        for meanings: [DictionaryMeaning], among savedSpellings: Set<String>
    ) -> [Int: Set<String>] {
        let ids = Set(meanings.map(\.id)).sorted()
        guard !ids.isEmpty, !savedSpellings.isEmpty, let dictionaryDB else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT spelling, entry_id FROM forms WHERE entry_id IN (\(placeholders))
            UNION ALL
            SELECT spelling, entry_id FROM sgjp_forms WHERE entry_id IN (\(placeholders))
            """
        return (try? dictionaryDB.read { connection in
            let statement = try connection.prepare(sql)
            for (index, id) in ids.enumerated() {
                try statement.bind(Int64(id), at: Int32(index + 1))
                try statement.bind(Int64(id), at: Int32(index + 1 + ids.count))
            }
            var related: [Int: Set<String>] = [:]
            while statement.step() {
                guard let spelling = statement.string(at: 0), savedSpellings.contains(spelling) else { continue }
                related[statement.int(at: 1), default: []].insert(spelling)
            }
            return related
        }) ?? [:]
    }
}
