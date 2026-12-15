import Foundation
import SQLite3
import Testing

/// One private database per test, populated from the app's actual migration.
final class TestDatabase {
    struct Failure: Error {
        let code: Int32
        let message: String
    }

    private let db: OpaquePointer

    init() throws {
        var handle: OpaquePointer?
        let code = sqlite3_open(":memory:", &handle)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open test database"
            sqlite3_close(handle)
            throw Failure(code: code, message: message)
        }
        db = handle
        try execute("PRAGMA foreign_keys=ON; PRAGMA recursive_triggers=ON; BEGIN IMMEDIATE;")
        for name in ["001_initial", "002_planning", "003_imports", "004_order_revisions"] {
            let url = try #require(Bundle.main.url(forResource: name, withExtension: "sql"))
            try execute(String(contentsOf: url, encoding: .utf8))
        }
        try execute("COMMIT")
    }

    deinit { sqlite3_close(db) }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(db, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw failure(code) }
    }

    func integer(_ sql: String) throws -> Int64 {
        try scalar(sql, type: SQLITE_INTEGER) { sqlite3_column_int64($0, 0) }
    }

    func text(_ sql: String) throws -> String {
        try scalar(sql, type: SQLITE_TEXT) { statement in
            guard let bytes = sqlite3_column_text(statement, 0) else { throw failure(SQLITE_NOMEM) }
            return String(cString: bytes)
        }
    }

    private func scalar<T>(_ sql: String, type: Int32, read: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw failure(code) }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW else { throw failure(step) }
        guard sqlite3_column_type(statement, 0) == type else {
            throw Failure(code: SQLITE_MISMATCH, message: "Unexpected scalar type or NULL in \(sql)")
        }
        return try read(statement)
    }

    private func failure(_ code: Int32) -> Failure {
        Failure(code: code, message: String(cString: sqlite3_errmsg(db)))
    }
}
