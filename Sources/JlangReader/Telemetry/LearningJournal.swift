import Foundation
import SQLite3

public actor LearningJournal {
    public struct Statistics: Sendable {
        public let count: Int
        public let bytes: Int64
    }

    private let folder: URL
    private var file: URL { folder.appending(path: "events.sqlite") }
    private enum Failure: Error { case database(Int32), incompatibleVersion, export }

    public init(directory: URL) {
        folder = directory.appending(path: "telemetry", directoryHint: .isDirectory)
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw Failure.database(result) }
    }

    private func statement(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var query: OpaquePointer?
        let result = sqlite3_prepare_v2(db, sql, -1, &query, nil)
        guard result == SQLITE_OK, let query else { throw Failure.database(result) }
        return query
    }

    private func database<T>(_ work: (OpaquePointer) throws -> T) throws -> T {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        var handle: OpaquePointer?
        let result = sqlite3_open(file.path, &handle)
        defer { sqlite3_close(handle) }
        guard result == SQLITE_OK, let db = handle else { throw Failure.database(result) }
        let version = try statement(db, "PRAGMA user_version")
        let row = sqlite3_step(version)
        let schema = sqlite3_column_int(version, 0)
        sqlite3_finalize(version)
        guard row == SQLITE_ROW, schema <= 1 else { throw Failure.incompatibleVersion }
        if schema == 0 {
            try execute(db, """
                BEGIN;
                CREATE TABLE events(id TEXT PRIMARY KEY, session TEXT, sequence INTEGER, visit TEXT, time REAL, payload TEXT);
                CREATE INDEX session_order ON events(session, sequence);
                CREATE INDEX visit_events ON events(visit);
                CREATE INDEX event_time ON events(time);
                CREATE INDEX content ON events(json_extract(payload, '$.action.presentation.book'),
                                               json_extract(payload, '$.action.presentation.chapter'),
                                               json_extract(payload, '$.action.presentation.start'))
                    WHERE json_type(payload, '$.action.presentation') IS NOT NULL;
                PRAGMA user_version = 1;
                COMMIT;
                """)
        }
        return try work(db)
    }

    public func append(_ events: [LearningEvent]) throws {
        guard !events.isEmpty else { return }
        try transaction { insert in
            for event in events { try insert(event) }
        }
    }

    private func transaction<T>(unique: Bool = false, _ work: ((LearningEvent) throws -> Void) throws -> T) throws -> T {
        try database { db in
            let insert = try statement(db, "INSERT INTO events VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING")
            defer { sqlite3_finalize(insert) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            try execute(db, "BEGIN IMMEDIATE")
            let result = try work { event in
                sqlite3_reset(insert)
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                let json = String(decoding: try encoder.encode(event), as: UTF8.self)
                guard sqlite3_bind_text(insert, 1, event.id.uuidString, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, event.session.uuidString, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 3, Int64(event.sequence)) == SQLITE_OK,
                      sqlite3_bind_text(insert, 4, event.visit?.uuidString, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 5, event.date.timeIntervalSince1970) == SQLITE_OK,
                      sqlite3_bind_text(insert, 6, json, -1, transient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE else { throw Failure.database(sqlite3_errcode(db)) }
                if unique && sqlite3_changes(db) != 1 { throw BackupError.invalid }
            }
            try execute(db, "COMMIT")
            return result
        }
    }

    public func statistics() throws -> Statistics {
        try database { db in
            let query = try statement(db, "SELECT count(*) FROM events")
            defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW else { throw Failure.database(sqlite3_errcode(db)) }
            let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            return Statistics(count: Int(sqlite3_column_int64(query, 0)), bytes: Int64(bytes))
        }
    }

    @discardableResult
    public func export(to url: URL) throws -> Int {
        try database { db in
            let query = try statement(db, "SELECT payload FROM events ORDER BY rowid")
            defer { sqlite3_finalize(query) }
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Failure.export }
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            var count = 0
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW, let line = sqlite3_column_text(query, 0) else { throw Failure.database(result) }
                var data = Data(bytes: line, count: Int(sqlite3_column_bytes(query, 0)))
                data.append(10)
                try output.write(contentsOf: data)
                count += 1
            }
            try output.synchronize()
            return count
        }
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}

extension LearningJournal {
    func restore(from file: URL) throws -> Int {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try transaction(unique: true) { insert in
            var buffer = Data(), count = 0
            while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                buffer.append(chunk)
                var start = buffer.startIndex
                while let newline = buffer[start...].firstIndex(of: 10) {
                    let line = buffer[start..<newline]
                    guard try decoder.decode(BackupVersion.self, from: line).version == 1 else { throw BackupError.incompatible }
                    try insert(decoder.decode(LearningEvent.self, from: line))
                    count += 1
                    start = buffer.index(after: newline)
                }
                buffer.removeSubrange(..<start)
                guard buffer.count < 16 * 1024 * 1024 else { throw BackupError.tooLarge }
            }
            guard buffer.isEmpty else { throw BackupError.invalid }
            return count
        }
    }
}
