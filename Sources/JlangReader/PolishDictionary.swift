import Foundation
import SQLite3

public struct DictionaryMeaning: Identifiable, Equatable, Sendable {
    public let id: Int
    public let headword: String
    public let partOfSpeech: String
    public let gloss: String
    let reflexiveGloss: String?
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

        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = """
            SELECT entries.id, entries.headword, entries.part, entries.gloss, entries.reflexive_gloss
            FROM forms JOIN entries ON entries.id = forms.entry_id
            WHERE forms.spelling = ?
            ORDER BY (entries.headword = forms.spelling) DESC, entries.id
            LIMIT 3
            """
        guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func lookup(_ spelling: String) -> [DictionaryMeaning] {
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
                    reflexiveGloss: sqlite3_column_text(query, 4).map { String(cString: $0) }
                ))
            }
            return matches
        }

        var results: [String: [DictionaryMeaning]] = [:]
        for spelling in spellings.sorted() {
            let exact = lookup(spelling)
            if exact.isEmpty, let plural = WordForms.activeParticipleLookup(for: spelling) {
                results[spelling] = lookup(plural).filter { $0.partOfSpeech == "verb" }
            } else {
                results[spelling] = exact
            }
        }
        return results
    }
}
