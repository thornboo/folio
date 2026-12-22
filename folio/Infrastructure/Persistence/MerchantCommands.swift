import Foundation
import GRDB

enum MerchantQueries {
    @discardableResult
    static func apply(_ db: Database, entries: inout [LedgerEntry], imports: ImportInbox) throws -> MerchantBook {
        let book = try read(db)
        guard !book.links.isEmpty else { return book }
        for index in entries.indices where entries[index].canonicalMerchant == nil {
            entries[index].canonicalMerchant = book.name(for: entries[index], in: imports)
        }
        return book
    }

    fileprivate static func read(_ db: Database) throws -> MerchantBook {
        // Preserve other uses of parties, including lenders and restricted accounts.
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT a.party_id,a.provider,a.alias,p.name,p.kind,p.archived_at
                FROM party_aliases a LEFT JOIN parties p ON p.id=a.party_id
                WHERE a.provider GLOB 'folio.merchant.*'
                """)
        var book = MerchantBook()
        for row in rows {
            let provider: String = row["provider"]
            let source = StatementSource(rawValue: String(provider.dropFirst("folio.merchant.".count)))
            let alias = MerchantAlias(source: source, original: row["alias"])
            guard alias.provider == provider, MerchantAlias.usable(alias.original),
                let name: String = row["name"], MerchantAlias.usable(name),
                (row["kind"] as String?) == "merchant", (row["archived_at"] as Int64?) == nil,
                book.links[alias] == nil
            else { throw BackupError.invalid }
            book.links[alias] = .init(alias: alias, partyID: row["party_id"], name: name)
        }
        return book
    }

    static func validate(_ db: Database) throws {
        let book = try read(db)
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT l.entity_id,l.new_value,o.actor,o.action FROM change_log l
                JOIN operations o ON o.id=l.operation_id
                WHERE l.entity='party_aliases' AND l.field='party_id' ORDER BY o.rowid
                """)
        var approved: [String: String] = [:]
        for row in rows {
            guard (row["actor"] as String) == "user", (row["action"] as String) == "edit" else {
                throw BackupError.invalid
            }
            approved[row["entity_id"]] = row["new_value"] as String?
        }
        guard approved.count == book.links.count,
            book.links.values.allSatisfy({ approved[$0.auditKey] == $0.partyID })
        else { throw BackupError.invalid }
    }
}

extension LedgerStore {
    func linkMerchants(_ aliases: Set<MerchantAlias>, as name: String, requestID: UUID = UUID()) async throws {
        guard let name = cleaned(name), MerchantAlias.usable(name), !aliases.isEmpty else {
            throw MerchantError.invalidName
        }
        let command = try LedgerCommand(requestID, date: Date())
        let keys = aliases.map { StatementValues.digest([$0.provider, $0.original, name]) }.sorted()
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "linkMerchants", values: keys, action: "edit") else { return }
            let book = try MerchantQueries.read(db)
            guard aliases.allSatisfy({ book.links[$0] == nil && MerchantAlias.usable($0.original) }) else {
                throw MerchantError.stale
            }
            let imports = try ImportQueries.inbox(db)
            var missing = aliases
            for entry in try ManualJournal.entries(db) {
                missing.subtract(MerchantAlias.observed(entry, in: imports))
                if missing.isEmpty { break }
            }
            guard missing.isEmpty else { throw MerchantError.stale }
            let partyID: String
            if let existing = book.links.values.first(where: { $0.name == name }) {
                partyID = existing.partyID
            } else {
                partyID = command.id
                try db.execute(
                    sql: "INSERT INTO parties(id,name,kind) VALUES (?,?,'merchant')", arguments: [partyID, name])
            }
            for alias in aliases {
                try db.execute(
                    sql: "INSERT INTO party_aliases(party_id,provider,alias) VALUES (?,?,?)",
                    arguments: [partyID, alias.provider, alias.original])
                let link = MerchantBook.Link(alias: alias, partyID: partyID, name: name)
                try command.log(db, entity: "party_aliases", key: link.auditKey, field: "party_id", new: partyID)
            }
        }
    }

    func unlinkMerchant(_ link: MerchantBook.Link, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "unlinkMerchant", values: [link.partyID, link.auditKey], action: "edit")
            else { return }
            guard try MerchantQueries.read(db).links[link.alias] == link else { throw MerchantError.stale }
            try db.execute(
                sql: "DELETE FROM party_aliases WHERE party_id=? AND provider=? AND alias=?",
                arguments: [link.partyID, link.alias.provider, link.alias.original])
            guard db.changesCount == 1 else { throw MerchantError.stale }
            try command.log(
                db, entity: "party_aliases", key: link.auditKey, field: "party_id", old: link.partyID, new: nil)
        }
    }
}

extension MerchantBook.Link {
    fileprivate var auditKey: String { StatementValues.digest([alias.provider, alias.original, name]) }
}
