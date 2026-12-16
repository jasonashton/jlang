import Foundation
import SQLite3

enum PolishFictionFrequency {
    private static let lemmaCounts: [String: Int] = {
        guard let url = Bundle.module.url(forResource: "GlossFrequencies", withExtension: "plist",
                                          subdirectory: "Dictionary"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListDecoder().decode([String: Int].self, from: data)) ?? [:]
    }()

    // A weak prior for the time before alignment arrives. A missing count is
    // unknown, not evidence that the other reading wins.
    static func likelyEntry(_ entries: [DictionaryMeaning], spelling: String) -> DictionaryMeaning? {
        guard entries.count == 2, entries[0].headword != entries[1].headword else { return nil }
        func count(_ entry: DictionaryMeaning) -> Int? {
            lemmaCounts["\(entry.headword)/\(entry.partOfSpeech)"]
        }
        guard let first = count(entries[0]), let second = count(entries[1]),
              max(first, second) >= 100, max(first, second) >= 10 * min(first, second) else { return nil }
        let winner = entries[first > second ? 0 : 1]
        let other = entries[first > second ? 1 : 0]
        // Whole-verb counts inflate participles and verbal nouns. Never
        // displace an exact headword with a more common inflection.
        guard winner.partOfSpeech != "verb", other.headword != spelling else { return nil }
        return winner
    }

    static func rates(for spellings: Set<String>) throws -> [String: Double] {
        guard let index = Bundle.module.url(forResource: "PolishFictionFrequency", withExtension: "sqlite",
                                            subdirectory: "Dictionary") else { return [:] }
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(index.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }

        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = "SELECT per_million FROM frequencies WHERE spelling = ?"
        guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var rates: [String: Double] = [:]
        for spelling in spellings.sorted() {
            try Task.checkCancellation()
            sqlite3_reset(query)
            if sqlite3_bind_text(query, 1, spelling, -1, transient) == SQLITE_OK,
               sqlite3_step(query) == SQLITE_ROW {
                rates[spelling] = sqlite3_column_double(query, 0)
            }
        }
        return rates
    }
}
