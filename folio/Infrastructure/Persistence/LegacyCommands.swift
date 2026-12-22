import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func commitLegacy(_ preview: LegacyPreview) async throws -> String {
        guard preview.canSave else { throw LegacyMigrationError.unresolved }
        let fingerprint = preview.receiptFingerprint
        return try await queue.write { db in
            let now = Date()
            let command = try LedgerCommand(preview.id, date: now)
            if try command.alreadyApplied(db) {
                let previous = try String.fetchOne(
                    db, sql: "SELECT fingerprint FROM legacy_batches WHERE id=?",
                    arguments: [command.id])
                guard previous == fingerprint else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let snapshot = try Self.snapshot(db, on: now)
            let plan = try LegacyPlanner.preview(
                preview.document, options: preview.options, snapshot: snapshot, now: now, id: preview.id)
            guard plan.items == preview.items, plan.totals == preview.totals,
                plan.balances == preview.balances, plan.accounts == preview.accounts
            else { throw LegacyMigrationError.stale }

            try command.startMigration(db, plan: plan, fingerprint: fingerprint)
            let labels = try LegacyClassification(db: db)
            try ImportPostings.validate(db) { batch in
                for item in plan.items where item.willSave {
                    try Task.checkCancellation()
                    switch item.decision {
                    case .add:
                        let posting = try LedgerCommand(UUID(), date: item.date)
                        try Self.postLegacy(
                            db, item: item, command: posting, batch: batch, labels: labels,
                            includeNotes: plan.options.includeNotes)
                        try command.saveOrigin(db, plan: plan, item: item, transactionID: posting.id, posting: posting)
                    case .link(let target):
                        try command.saveOrigin(db, plan: plan, item: item, transactionID: target, posting: nil)
                    default: throw LegacyMigrationError.unresolved
                    }
                }
            }

            // Check the posted journal and actual balances before releasing the write lock.
            try LegacyQueries.validate(db, batchID: command.id)
            var balances = Dictionary(uniqueKeysWithValues: try Self.cashAccounts(db).map { ($0.id, $0.balanceFen) })
            for card in try CreditQueries.accounts(db) {
                balances[card.id] = card.outstandingFen - card.creditBalanceFen
            }
            let cash = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
            guard cash == plan.totals.cashAfterFen, plan.balances.allSatisfy({ balances[$0.id] == $0.afterFen })
            else { throw LegacyMigrationError.verification }
            return command.id
        }
    }

    private static func postLegacy(
        _ db: Database, item: LegacyItem, command: LedgerCommand, batch: ImportPostings,
        labels: LegacyClassification, includeNotes: Bool
    ) throws {
        guard let account = item.accountID else { throw LegacyMigrationError.missingAccount }
        let row = item.row
        let category = try labels.categoryID(path: item.category, kind: row.kind)
        let project = try labels.projectID(name: item.project)
        let draft = EntryDraft(
            kind: row.kind, amountFen: row.amountFen, accountID: account, destinationID: item.destinationID,
            channel: row.channel, memo: includeNotes ? row.memo ?? row.merchant : row.merchant, category: item.category)
        try postEntry(
            db, command: command, input: draft, batch: batch, historical: item.historical,
            categoryInput: category.map(CategoryInput.preserving) ?? .explicitChoice,
            projectID: project, fromLegacy: true)
        try labels.attach(tags: row.tags, to: command.id, kind: row.kind)
    }
}

extension LedgerCommand {
    fileprivate func startMigration(_ db: Database, plan: LegacyPreview, fingerprint: String) throws {
        let t = plan.totals
        try start(db, action: "import")
        // Payment evidence has a payload_hash. A ledger export does not grant
        // statement coverage, auto-post authority or a verified merchant identity.
        try db.execute(
            sql: """
                INSERT INTO import_batches(id,operation_id,provider,duplicate_count,skipped_count) VALUES (?,?,?,?,?)
                """, arguments: [id, id, plan.document.provider.rawValue, t.duplicates, t.skipped])
        try db.execute(
            sql: """
                INSERT INTO legacy_batches(id,fingerprint,added,historical,matched,expense_minor,income_minor,transfer_minor,
                                           cash_before,cash_after) VALUES (?,?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                id, fingerprint, t.added, t.historical, t.matched, t.expenseFen, t.incomeFen, t.transferFen,
                t.cashBeforeFen, t.cashAfterFen,
            ])
        for b in plan.balances {
            try db.execute(
                sql: """
                    INSERT INTO legacy_balances(batch_id,account_id,before_minor,after_minor) VALUES (?,?,?,?)
                    """, arguments: [id, b.id, b.beforeFen, b.afterFen])
        }
    }

    fileprivate func saveOrigin(
        _ db: Database, plan: LegacyPreview, item: LegacyItem, transactionID: String, posting: LedgerCommand?
    ) throws {
        let event = UUID().uuidString
        let row = item.row
        let provider = plan.document.provider.rawValue
        let scope = StatementValues.digest([provider, row.book ?? ""])
        let eventType: String
        switch row.kind {
        case .expense: eventType = "debit"
        case .income: eventType = "credit"
        case .transfer: eventType = "transfer"
        default: throw LegacyMigrationError.invalid
        }
        let sourceCategory = cleaned(LegacyCategoryKey(row: row).path)
        let occurred = Int64(item.date.timeIntervalSince1970.rounded(.down))
        let direction = row.kind == .income ? "in" : "out"
        try db.cachedStatement(
            sql: """
                INSERT INTO source_events(id,provider,source_scope,event_type,received_at,occurred_at,amount_minor,direction,
                                          account_id,merchant_hint,state,import_id,method_hint,category_hint,date_only)
                VALUES (?,?,?,?,?,?,?,?,?,?,'accepted',?,?,?,?)
                """
        ).execute(arguments: [
            event, provider, scope, eventType, seconds, occurred, row.amountFen, direction, item.accountID,
            row.merchant, id, row.channel, sourceCategory, row.dateOnly,
        ])
        try (posting ?? self).linkSource(
            db, eventID: event, transactionID: transactionID, batch: id, created: posting != nil)
        try db.cachedStatement(
            sql: "INSERT INTO batch_events(batch_id,event_id,disposition) VALUES (?,?,?)"
        ).execute(arguments: [id, event, posting == nil ? "matched" : "added"])
        let tags = String(decoding: try JSONEncoder().encode(row.tags), as: UTF8.self)
        let memo = plan.options.includeNotes ? row.memo : nil
        try db.cachedStatement(
            sql: """
                INSERT INTO legacy_rows(event_id,batch_id,source_row,fingerprint,occurrence,source_key,book,source_account,
                                        source_category,source_project,memo,tags,historical)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                """
        ).execute(arguments: [
            event, id, item.id, item.fingerprint, item.occurrence, item.sourceKey, row.book, row.account,
            sourceCategory, row.project, memo, tags, item.historical,
        ])
    }
}

extension LegacyPreview {
    fileprivate var receiptFingerprint: String {
        var fields = [
            "legacy-batch-1", document.provider.rawValue, String(options.includeNotes),
            String(options.booksAsProjects), String(options.historyOnly), String(totals.skipped),
        ]
        for item in items {
            fields += [
                String(item.id), item.fingerprint, String(item.occurrence), String(item.date.timeIntervalSince1970),
                item.accountID ?? "", item.destinationID ?? "", item.category ?? "", item.project ?? "",
                String(item.historical),
            ]
            switch item.decision {
            case .add: fields.append("add")
            case .link(let id): fields += ["link", id]
            case .duplicate(let id): fields += ["duplicate", id]
            case .review(let reason): fields += ["review", reason]
            case .skip: fields.append("skip")
            }
        }
        return StatementValues.digest(fields)
    }
}
