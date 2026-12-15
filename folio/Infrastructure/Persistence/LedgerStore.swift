import Foundation
import GRDB

/// One queue per ledger. The application owns the lifetime of the live store.
struct LedgerStore: Sendable {
    enum OpenError: Error {
        case missingMigration, unsupportedVersion, unrecognizedDatabase
    }

    let queue: DatabaseQueue

    static func open(at file: URL) async throws -> LedgerStore {
        // This nonisolated async entry point keeps file I/O and migrations off the main actor.
        try LedgerStore(file: file)
    }

    private init(file: URL) throws {
        guard let url = Bundle.main.url(forResource: "001_initial", withExtension: "sql") else {
            throw OpenError.missingMigration
        }
        let sql = try String(contentsOf: url, encoding: .utf8)
        let directory = file.deletingLastPathComponent()
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: protection)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA recursive_triggers = ON")
        }
        let queue = try DatabaseQueue(path: file.path, configuration: config)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("001_initial", foreignKeyChecks: .immediate) { db in
            try db.execute(sql: sql)
        }
        try queue.read { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            guard let version, (0...1).contains(version), try !migrator.hasBeenSuperseded(db) else {
                throw OpenError.unsupportedVersion
            }
            let initialized = try migrator.hasCompletedMigrations(db)
            if initialized {
                guard version == 1, try db.tableExists("transactions"), try db.tableExists("postings") else {
                    throw OpenError.unrecognizedDatabase
                }
            } else {
                let existing = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT count(*) FROM sqlite_schema
                        WHERE name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'
                        """)
                guard version == 0, existing == 0 else { throw OpenError.unrecognizedDatabase }
            }
        }
        try FileManager.default.setAttributes(protection, ofItemAtPath: file.path)
        try migrator.migrate(queue)
        self.queue = queue
    }

    func close() async throws {
        try queue.close()
    }
}
