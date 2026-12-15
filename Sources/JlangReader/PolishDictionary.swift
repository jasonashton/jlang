import Foundation
import SQLite3

public struct DictionaryMeaning: Identifiable, Equatable, Sendable {
    public let id: Int
    public let headword: String
    public let partOfSpeech: String
    public let gloss: String
    let reflexiveGloss: String?
    let allowsInlineGloss: Bool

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

public enum PolishDictionary {
    public static func inflections(for spelling: String, entry: DictionaryMeaning) -> [String] {
        guard let index = Bundle.module.url(forResource: "PolishGrammar", withExtension: "sqlite",
                                            subdirectory: "Dictionary") else { return [] }
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(index.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = """
            SELECT tags.value FROM analyses JOIN tags ON tags.id = analyses.tag_id
            WHERE analyses.entry_id = ? AND analyses.spelling = ? ORDER BY tags.value
            """
        guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK else { return [] }
        sqlite3_bind_int64(query, 1, Int64(entry.id))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(query, 2, WordForms.key(for: spelling), -1, transient)
        var forms: [String] = []
        while sqlite3_step(query) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(query, 0),
                  let form = describeInflection(String(cString: raw)), !forms.contains(form) else { continue }
            forms.append(form)
        }
        return forms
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
        guard !spellings.isEmpty else { return [:] }
        guard let connection = openIndex() else { return [:] }
        defer { sqlite3_close(connection) }

        func makeQuery(table: String, inlineColumn: String) -> OpaquePointer? {
            let sql = """
                SELECT entries.id, entries.headword, entries.part, entries.gloss, entries.reflexive_gloss, \(inlineColumn)
                FROM \(table) AS forms JOIN entries ON entries.id = forms.entry_id
                WHERE forms.spelling = ?
                ORDER BY (entries.headword = forms.spelling) DESC, entries.id
                LIMIT 3
                """
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK else { return nil }
            return query
        }

        guard let query = makeQuery(table: "forms", inlineColumn: "1") else { return [:] }
        defer { sqlite3_finalize(query) }
        let fallbackQuery = makeQuery(table: "sgjp_forms", inlineColumn: "forms.allows_inline")
        defer { sqlite3_finalize(fallbackQuery) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func lookup(_ spelling: String, using query: OpaquePointer) -> [DictionaryMeaning] {
            sqlite3_reset(query)
            guard sqlite3_bind_text(query, 1, spelling, -1, transient) == SQLITE_OK else { return [] }
            var matches: [DictionaryMeaning] = []
            while sqlite3_step(query) == SQLITE_ROW {
                guard let headword = sqlite3_column_text(query, 1),
                      let part = sqlite3_column_text(query, 2),
                      let gloss = sqlite3_column_text(query, 3) else { continue }
                matches.append(DictionaryMeaning(
                    id: Int(sqlite3_column_int64(query, 0)),
                    headword: String(cString: headword),
                    partOfSpeech: String(cString: part),
                    gloss: String(cString: gloss),
                    reflexiveGloss: sqlite3_column_text(query, 4).map { String(cString: $0) },
                    allowsInlineGloss: sqlite3_column_int(query, 5) != 0
                ))
            }
            return matches
        }

        var results: [String: [DictionaryMeaning]] = [:]
        for spelling in spellings.sorted() {
            var matches = lookup(spelling, using: query)
            if matches.isEmpty, let plural = WordForms.activeParticipleLookup(for: spelling) {
                matches = lookup(plural, using: query).filter { $0.partOfSpeech == "verb" }
            }
            if matches.isEmpty, let fallbackQuery {
                matches = lookup(spelling, using: fallbackQuery)
            }
            results[spelling] = matches
        }
        return results
    }

    public static func relatedSpellings(
        for meanings: [DictionaryMeaning], among savedSpellings: Set<String>
    ) -> [Int: Set<String>] {
        let ids = Set(meanings.map(\.id)).sorted()
        guard !ids.isEmpty, !savedSpellings.isEmpty, let connection = openIndex() else { return [:] }
        defer { sqlite3_close(connection) }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = """
            SELECT spelling, entry_id FROM forms WHERE entry_id IN (\(placeholders))
            UNION ALL
            SELECT spelling, entry_id FROM sgjp_forms WHERE entry_id IN (\(placeholders))
            """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK else { return [:] }
        for (index, id) in ids.enumerated() {
            sqlite3_bind_int64(query, Int32(index + 1), Int64(id))
            sqlite3_bind_int64(query, Int32(index + 1 + ids.count), Int64(id))
        }
        var related: [Int: Set<String>] = [:]
        while sqlite3_step(query) == SQLITE_ROW {
            guard let spelling = sqlite3_column_text(query, 0).map({ String(cString: $0) }),
                  savedSpellings.contains(spelling) else { continue }
            related[Int(sqlite3_column_int64(query, 1)), default: []].insert(spelling)
        }
        return related
    }

    private static func openIndex() -> OpaquePointer? {
        guard let database = Bundle.module.url(forResource: "Polish", withExtension: "sqlite", subdirectory: "Dictionary")
        else { return nil }
        var connection: OpaquePointer?
        guard sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return nil
        }
        return connection
    }
}
