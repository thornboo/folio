import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func commitImport(_ preview: ImportPreview, requestID: UUID = UUID(), permit: RulePermit? = nil) async throws
        -> String
    {
        let payload = preview.fingerprint
        return try await queue.write { db in
            if try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM operations WHERE id=?)",
                arguments: [requestID.uuidString]) == true
            {
                let previous = try String.fetchOne(
                    db, sql: "SELECT payload_hash FROM import_batches WHERE id=?", arguments: [requestID.uuidString])
                guard previous == payload || (preview.automaticCount == 0 && previous == preview.legacyFingerprint)
                else {
                    throw LedgerError.mismatchedRetry
                }
                return requestID.uuidString
            }
            let grant = try permit?.claimImport(on: queue)
            let rules = try Self.writeImport(db, preview: preview, requestID: requestID, grant: grant)
            try permit?.finish(started: rules.batch.seconds, expires: rules.expires)
            return rules.batch.id
        }
    }

    /// Recheck every posting while holding the transaction. The caller owns the
    /// outer transaction so a mixed-platform photo selection can roll back as one.
    static func writeImport(
        _ db: Database, preview: ImportPreview, requestID: UUID, grant: RulePermit.ImportGrant?,
        postingTime: Int64? = nil, postingIDs: [Int: UUID] = [:]
    ) throws -> ImportRulePlan {
        let payload = preview.fingerprint
        let current = try ImportQueries.preview(db, document: preview.document, options: preview.options)
        guard current.items == preview.items, current.accounts == preview.accounts else { throw ImportError.stale }
        guard current.importCount > 0 else { throw ImportError.noChanges }
        let rules = try ImportRulePlan(
            db, requestID: requestID, current: current, shown: preview, grant: grant, postingTime: postingTime)
        let batch = rules.batch
        // One timestamp for the batch, its evidence and any rule receipts, even when queued.
        try db.execute(
            sql: "INSERT INTO operations(id,actor,action,created_at) VALUES (?,'user','import',?)",
            arguments: [batch.id, batch.seconds])
        try db.execute(
            sql: """
                INSERT INTO import_batches(id,operation_id,provider,payload_hash,duplicate_count,skipped_count)
                VALUES (?,?,?,?,?,?)
                """,
            arguments: [
                batch.id, batch.id, current.document.source.rawValue, payload, current.duplicates, current.skipped,
            ])
        try ImportPostings.validate(db) { postings in
            var seen: Set<String> = []
            for item in current.items where item.decision != .excluded {
                let line = item.line
                guard seen.insert(line.id).inserted else { continue }
                let disposition: String
                var posted: String?
                let fund = try item.settlement.map { settlement in
                    let active = try FundQueries.open(db, id: settlement.itemID, on: line.day)
                    guard FundSettlement(active) == settlement, active.accountID == item.accountID,
                        item.decision == .post || item.isMatch
                    else { throw ImportError.stale }
                    try FundQueries.release(db, item: active, at: line.seconds, batch: postings)
                    return active
                }
                switch item.decision {
                case .excluded: continue
                case .duplicate: disposition = "duplicate"
                case .review(let reason):
                    try batch.storeEvidence(db, item: item, document: current.document, reason: reason)
                    disposition = reason == .conflict ? "conflict" : "added"
                case .match(let id):
                    if let fund {
                        let association = try LedgerCommand(UUID(), date: line.date)
                        try association.start(db, action: "reconcile")
                        try FundQueries.append(
                            db, item: fund, command: association, action: .settled, amount: line.amountFen,
                            transaction: id, automatic: true, linkedExisting: true)
                    }
                    try batch.storeEvidence(db, item: item, document: current.document, reason: nil)
                    try batch.linkSource(db, eventID: line.id, transactionID: id, batch: batch.id, created: false)
                    if item.settlesNotice {
                        try batch.log(db, entity: "source_events", key: line.id, field: "notice_settlement", new: id)
                    }
                    disposition = "matched"
                case .post:
                    // Reconciliation previews reserve IDs so a later bank receipt
                    // can point to the exact payment the user reviewed.
                    let command = try LedgerCommand(postingIDs[item.id] ?? UUID(), date: line.date)
                    try postStatementLine(
                        db, command: command, item: item, preview: current, batch: postings, fund: fund)
                    try batch.storeEvidence(db, item: item, document: current.document, reason: nil)
                    try command.linkSource(
                        db, eventID: line.id, transactionID: command.id, batch: batch.id, created: true)
                    posted = command.id
                    disposition = "added"
                }
                try db.cachedStatement(
                    sql: "INSERT INTO batch_events(batch_id,event_id,disposition) VALUES (?,?,?)"
                ).execute(arguments: [batch.id, line.id, disposition])
                if let posted { try rules.classify(db, item: item, transaction: posted) }
            }
        }
        return rules
    }

    private static func postStatementLine(
        _ db: Database, command: LedgerCommand, item: ImportProposal, preview: ImportPreview,
        batch: ImportPostings, fund: FundItem?
    ) throws {
        let line = item.line
        if let fund, let expense = fund.expenseID {
            guard let original = try ManualJournal.entries(db, id: expense).first,
                let evidence = item.refundEvidence(document: preview.document)
            else { throw ImportError.stale }
            try postRefund(
                db, command: command, original: original, amountFen: line.amountFen,
                evidence: evidence, trackingID: fund.id, automatic: true)
            batch.resetCredit()
            return
        }
        guard let kind = line.kind.ordinary, let account = item.accountID else { throw ImportError.invalidChoice }
        let draft = EntryDraft(
            kind: kind, amountFen: line.amountFen, accountID: account,
            channel: preview.document.source.name, memo: line.merchant, category: item.category)
        let explicit = preview.options.categories[line.row] != nil
        try postEntry(
            db, command: command, input: draft, batch: batch, historical: item.historical,
            categoryInput: explicit ? .explicitChoice : .importHint)
        if let fund {
            try FundQueries.append(
                db, item: fund, command: command, action: .settled, amount: line.amountFen,
                transaction: command.id, automatic: true)
        }
        if explicit || item.category != line.category {
            // Keep the file's original label even when the preview selected a different one.
            try command.log(
                db, entity: "source_events", key: line.id,
                field: explicit ? "chosen_category" : "suggested_category", old: line.category, new: item.category)
        }
    }
}

extension LedgerCommand {
    fileprivate func storeEvidence(
        _ db: Database, item: ImportProposal, document: StatementDocument, reason: ImportReason?
    ) throws {
        let line = item.line
        let state = reason == nil ? "accepted" : "pending"
        // An explicitly undone observation may be adopted by a later batch. Prior links and
        // batch dispositions remain in the audit trail. Never replace the original observation.
        try db.cachedStatement(
            sql: """
                INSERT INTO source_events(id,provider,source_scope,event_type,external_id,received_at,occurred_at,
                    amount_minor,direction,account_id,merchant_hint,state,revision_of,import_id,method_hint,category_hint,
                    review_reason,date_only,identified_merchant)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                    import_id=excluded.import_id, account_id=excluded.account_id, category_hint=excluded.category_hint,
                    review_reason=excluded.review_reason, state=excluded.state
                WHERE EXISTS (SELECT 1 FROM import_batches b WHERE b.id=source_events.import_id AND b.undone_by IS NOT NULL)
                """
        ).execute(arguments: [
            line.id, document.source.rawValue, document.scope, line.kind.rawValue, line.externalID,
            seconds, line.seconds, line.amountFen, line.direction?.rawValue, item.accountID, line.merchant, state,
            item.conflictsWith, id, line.method, item.category, reason?.rawValue, line.dateOnly,
            line.identifiedMerchant,
        ])
        guard db.changesCount == 1 else { throw ImportError.stale }
    }

    func linkSource(_ db: Database, eventID: String, transactionID: String, batch: String, created: Bool) throws {
        try db.cachedStatement(
            sql: """
                INSERT INTO source_links(id,event_id,transaction_id,operation_id,import_id,created_entry)
                VALUES (?,?,?,?,?,?)
                """
        ).execute(arguments: [UUID().uuidString, eventID, transactionID, id, batch, created])
    }
}

extension ImportPreview {
    fileprivate var fingerprint: String {
        // An explicit choice can confirm the same label as the file or deliberately clear it.
        let explicit = items.filter { $0.decision == .post && options.categories[$0.line.row] != nil }
        let prior = StatementValues.digest(["import-v7", legacyFingerprint] + explicit.map(\.line.id))
        guard automaticCount > 0 else { return prior }
        var fields = ["import-v8", prior]
        for item in items {
            guard let notice = ruleNotices[item.line.row], notice.applies else { continue }
            fields += [item.line.id, notice.grantID, notice.category.id, notice.cycle]
        }
        return StatementValues.digest(fields)
    }

    fileprivate var legacyFingerprint: String {
        var fields = [document.source.rawValue, document.scope, String(skipped)]
        for item in items {
            fields.append(contentsOf: [
                item.line.id, item.accountID ?? "", item.category ?? "", String(item.historical),
            ])
            if let fund = item.settlement {
                fields += ["fund", fund.itemID, fund.kind.rawValue, String(fund.amountFen), fund.expenseID ?? ""]
            }
            switch item.decision {
            case .post: fields.append("post")
            case .match(let id): fields.append("match:" + id)
            case .review(let reason): fields.append("review:" + reason.rawValue)
            case .duplicate: fields.append("duplicate")
            case .excluded: fields.append("excluded")
            }
        }
        return StatementValues.digest(fields)
    }
}

/// The writer already serializes the entire batch. Check cross-entry totals once, before GRDB
/// can commit. Individual journals still pass the same SQL constraints and credit checks.
final class ImportPostings {
    private var cards: [String: CreditAccount]?
    private var used: [String: Int64] = [:]

    func resetCredit() {
        cards = nil
        used.removeAll()
    }
    private var days: Set<String> = []

    private init() {}

    static func validate(_ db: Database, _ body: (ImportPostings) throws -> Void) throws {
        let batch = ImportPostings()
        try body(batch)
        guard !batch.days.isEmpty else { return }
        _ = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
        if batch.days.count > 8 {
            // Multi-year migrations should not rebuild the ledger for each day.
            var amounts: [String: Int64] = [:]
            for entry in try ManualJournal.entries(db) where batch.days.contains(entry.businessDay) {
                amounts[entry.businessDay] = try sumFen(amounts[entry.businessDay] ?? 0, entry.expenseFen)
            }
        } else {
            for day in batch.days { _ = try ManualJournal.spending(db, on: day) }
        }
        _ = try CreditQueries.accounts(db)
    }

    func include(day: String) {
        days.insert(day)
    }

    func charge(_ db: Database, accountID: String, amount: Int64) throws -> CreditAccount {
        if cards == nil {
            cards = try Dictionary(uniqueKeysWithValues: CreditQueries.accounts(db).map { ($0.id, $0) })
        }
        guard let card = cards?[accountID] else { throw LedgerError.invalidAccount }
        let total = try sumFen(used[accountID] ?? 0, amount)
        if let available = card.purchaseCapacityFen, total > available { throw CreditError.overLimit }
        _ = try sumFen(card.outstandingFen, total)
        used[accountID] = total
        return card
    }
}
