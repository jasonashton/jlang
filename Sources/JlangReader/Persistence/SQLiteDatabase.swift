import Foundation
import SQLite3

/// A thread-safe wrapper around a reusable read-only SQLite database connection.
final class SQLiteDatabase: @unchecked Sendable {
    enum DatabaseError: Error {
        case openFailed(Int32)
        case prepareFailed(Int32)
        case bindFailed(Int32)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let url: URL
    private let lock = NSLock()
    private var connection: OpaquePointer?

    init(url: URL) {
        self.url = url
    }

    deinit {
        if let connection {
            sqlite3_close(connection)
        }
    }

    /// Opens a bundled SQLite resource from `Bundle.module` if present.
    static func bundled(resource: String, subdirectory: String = "Dictionary") -> SQLiteDatabase? {
        guard let url = Bundle.module.url(forResource: resource, withExtension: "sqlite", subdirectory: subdirectory) else {
            return nil
        }
        return SQLiteDatabase(url: url)
    }

    /// Executes a synchronous read transaction on the database connection under the internal lock.
    func read<T>(_ body: (Connection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        let handle = try openIfNeeded()
        return try body(Connection(handle: handle))
    }

    private func openIfNeeded() throws -> OpaquePointer {
        if let connection { return connection }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw DatabaseError.openFailed(code)
        }
        connection = handle
        return handle
    }

    struct Connection {
        fileprivate let handle: OpaquePointer

        func prepare(_ sql: String) throws -> Statement {
            var statement: OpaquePointer?
            let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
            guard code == SQLITE_OK, let statement else {
                sqlite3_finalize(statement)
                throw DatabaseError.prepareFailed(code)
            }
            return Statement(handle: statement)
        }
    }

    final class Statement {
        private let handle: OpaquePointer

        fileprivate init(handle: OpaquePointer) {
            self.handle = handle
        }

        deinit {
            sqlite3_finalize(handle)
        }

        func reset() {
            sqlite3_reset(handle)
            sqlite3_clear_bindings(handle)
        }

        func bind(_ value: String, at index: Int32) throws {
            let code = sqlite3_bind_text(handle, index, value, -1, SQLiteDatabase.transient)
            guard code == SQLITE_OK else { throw DatabaseError.bindFailed(code) }
        }

        func bind(_ value: Int64, at index: Int32) throws {
            let code = sqlite3_bind_int64(handle, index, value)
            guard code == SQLITE_OK else { throw DatabaseError.bindFailed(code) }
        }

        func step() -> Bool {
            sqlite3_step(handle) == SQLITE_ROW
        }

        func string(at column: Int32) -> String? {
            sqlite3_column_text(handle, column).map { String(cString: $0) }
        }

        func int(at column: Int32) -> Int {
            Int(sqlite3_column_int64(handle, column))
        }

        func bool(at column: Int32) -> Bool {
            sqlite3_column_int(handle, column) != 0
        }

        func double(at column: Int32) -> Double {
            sqlite3_column_double(handle, column)
        }
    }
}
