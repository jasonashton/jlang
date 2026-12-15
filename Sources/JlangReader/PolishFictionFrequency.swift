import Foundation
import SQLite3

enum PolishFictionFrequency {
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
