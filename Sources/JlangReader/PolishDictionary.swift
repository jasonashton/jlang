import Foundation
import SQLite3

public struct DictionaryMeaning: Identifiable, Equatable, Sendable {
    public let id: Int
    public let headword: String
    public let partOfSpeech: String
    public let gloss: String
    let reflexiveGloss: String?
    let allowsInlineGloss: Bool
}

public enum PolishDictionary {
    public static func meanings(for word: String) -> [DictionaryMeaning] {
        let spelling = WordForms.key(for: word)
        return meanings(forSpellings: [spelling])[spelling] ?? []
    }

    public static func meanings(forSpellings spellings: Set<String>) -> [String: [DictionaryMeaning]] {
        guard !spellings.isEmpty else { return [:] }
        guard let database = Bundle.module.url(forResource: "Polish", withExtension: "sqlite", subdirectory: "Dictionary") else {
            return [:]
        }

        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }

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
}
