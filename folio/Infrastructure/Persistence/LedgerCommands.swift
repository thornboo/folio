import Foundation
import GRDB

extension LedgerStore {
    /// A manual request owns one account or transaction. Its stable ID also serves as the operation ID.
    @discardableResult
    func addAccount(
        name: String, kind: AccountKind, openingFen: Int64, requestID: UUID = UUID(), date: Date? = nil,
        basis: OpeningBasis = .startOfDay
    ) async throws -> String {
        guard let name = cleaned(name) else { throw LedgerError.invalidName }
        guard kind.canIncludeInCash else { throw LedgerError.invalidAccount }
        guard openingFen >= 0 else { throw LedgerError.invalidAmount }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                            SELECT 1 FROM accounts a
                            LEFT JOIN postings p ON p.transaction_id = a.id AND p.account_id = a.id
                            WHERE a.id = ? AND a.kind = ? AND a.name = ? AND COALESCE(p.amount_minor,0) = ?
                            AND (? OR a.known_from = ?)
                            AND (a.opening_through IS NOT NULL) = ?
                            AND (? OR a.opening_through IS NULL OR a.opening_through = ?)
                        )
                        """,
                    arguments: [
                        command.id, kind.rawValue, name, openingFen, date == nil, command.day,
                        basis == .current, date == nil, command.seconds,
                    ])
                guard exists == true else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try command.createAccount(db, name: name, kind: kind, basis: basis)
            if openingFen > 0 {
                let equity = try counterpart(db, kind: .equity)
                try command.beginJournal(db, kind: "opening")
                try command.insertLine(db, account: command.id, amount: openingFen)
                try command.insertLine(db, account: equity, amount: -openingFen)
                try command.post(db)
            }
            return command.id
        }
    }

    @discardableResult
    func record(_ draft: EntryDraft, requestID: UUID = UUID(), date: Date? = nil, settling bill: PlannedBill? = nil)
        async throws -> String
    {
        guard draft.kind != .repayment else { throw CreditError.invalidRepayment }
        guard draft.amountFen > 0 else { throw LedgerError.invalidAmount }
        if let bill, draft.kind != .expense || draft.amountFen != bill.amountFen {
            throw PlanningError.unmatchedExpense
        }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        let input = EntryDraft(
            kind: draft.kind, amountFen: draft.amountFen, accountID: draft.accountID,
            destinationID: draft.destinationID, channel: cleaned(draft.channel),
            memo: cleaned(draft.memo), category: cleaned(draft.category))
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                // Use the link made by this request, even if it has since been removed or reassigned.
                let originalBill = try String.fetchOne(
                    db,
                    sql: """
                        SELECT entity_id FROM change_log WHERE operation_id=? AND entity='cash_commitments'
                        AND field='settled_by' AND new_value=?
                        """, arguments: [command.id, command.id])
                let wishPurchase = try String.fetchOne(
                    db, sql: "SELECT goal_id FROM goal_purchases WHERE operation_id=?", arguments: [command.id])
                guard originalBill == bill?.id, wishPurchase == nil,
                    let existing = try ManualJournal.entries(db, id: command.id).first, existing.draft == input,
                    date == nil || Int64(existing.occurredAt.timeIntervalSince1970) == command.seconds
                else {
                    throw LedgerError.mismatchedRetry
                }
                return command.id
            }
            try Self.postEntry(db, command: command, input: input, settling: bill)
            return command.id
        }
    }

    enum CategoryInput: Equatable, Sendable {
        case manual, importHint, explicitChoice
        case preserving(String)
    }

    /// Import decisions use the same posting rules inside their enclosing write transaction.
    static func postEntry(
        _ db: Database, command: LedgerCommand, input: EntryDraft, settling bill: PlannedBill? = nil,
        batch: ImportPostings? = nil, historical: Bool = false, categoryInput: CategoryInput = .manual,
        projectID: String? = nil, fromLegacy: Bool = false
    ) throws {
        guard input.amountFen > 0 else { throw LedgerError.invalidAmount }
        if let bill, input.kind != .expense || bill.amountFen != input.amountFen {
            throw PlanningError.unmatchedExpense
        }
        if historical {
            guard bill == nil,
                input.kind == .expense || input.kind == .income || (fromLegacy && input.kind == .transfer)
            else { throw ImportError.invalidChoice }
        }
        let funding = try command.checkAccount(
            input.accountID, in: db, allowCredit: input.kind == .expense && (!historical || fromLegacy),
            timing: historical ? (fromLegacy ? .migrationHistory : .historical) : .current
        )
        if let bill {
            try command.prepareBill(db, bill: bill)
            if !funding.isCredit {
                guard let payer = try Self.cashAccounts(db, matching: input.accountID).first,
                    payer.availableToPayFen >= input.amountFen
                else { throw PlanningError.insufficientBalance }
            }
        }
        try command.start(db, action: "record")
        try command.beginJournal(db, kind: input.kind.rawValue, channel: input.channel, memo: input.memo)
        switch input.kind {
        case .expense, .income:
            guard input.destinationID == nil else { throw LedgerError.invalidTransfer }
            let isExpense = input.kind == .expense
            let delta = isExpense ? -input.amountFen : input.amountFen
            let other = try counterpart(db, kind: isExpense ? .expense : .income)
            try command.insertLine(db, account: input.accountID, amount: delta)
            let line = try command.insertLine(db, account: other, amount: -delta)
            if input.category != nil || categoryInput == .explicitChoice {
                try command.reclassify(db, line: line, name: input.category, kind: input.kind, source: categoryInput)
            }
            if isExpense, let projectID {
                try command.setProject(db, line: line, from: nil, to: projectID)
            }
            // An opening debt already covers historical card purchases.
            if funding.isCredit && !historical {
                try command.scheduleCredit(db, accountID: input.accountID, amount: input.amountFen, batch: batch)
            }
        case .transfer:
            guard let destination = input.destinationID, destination != input.accountID, input.category == nil
            else {
                throw LedgerError.invalidTransfer
            }
            try command.checkAccount(destination, in: db, timing: historical ? .migrationHistory : .current)
            try command.insertLine(db, account: input.accountID, amount: -input.amountFen)
            try command.insertLine(db, account: destination, amount: input.amountFen)
        case .repayment, .refund, .loanDraw, .loanOut, .collection:
            throw CreditError.invalidRepayment
        }
        try command.post(db, batch: batch)
        if batch == nil, funding.isCredit { _ = try CreditQueries.account(input.accountID, in: db) }
        if let bill { try command.settleBill(db, billID: bill.id, entryID: command.id) }
    }

    /// Edits a posted entry cleanly without altering the immutable double-entry journal schema.
    /// Category-only edits update `posting_details` in place (works even on billed or imported entries).
    /// Financial or memo edits atomically reverse the old entry and post the updated entry.
    @discardableResult
    func updateEntry(id: String, to draft: EntryDraft, date: Date, requestID: UUID = UUID()) async throws -> String {
        guard draft.kind == .expense || draft.kind == .income || draft.kind == .transfer else {
            throw CreditError.invalidRepayment
        }
        guard draft.amountFen > 0 else { throw LedgerError.invalidAmount }
        let input = EntryDraft(
            kind: draft.kind, amountFen: draft.amountFen, accountID: draft.accountID,
            destinationID: draft.kind == .transfer ? draft.destinationID : nil,
            channel: cleaned(draft.channel), memo: cleaned(draft.memo),
            category: draft.kind == .transfer ? nil : cleaned(draft.category))
        let targetSeconds = Int64(date.timeIntervalSince1970.rounded(.down))
        return try await queue.write { db in
            let recordCommand = try LedgerCommand(requestID, date: date)
            if try recordCommand.alreadyApplied(db) {
                if let existing = try ManualJournal.entries(db, id: recordCommand.id).first, existing.draft == input {
                    return recordCommand.id
                }
                if let same = try ManualJournal.entries(db, id: id).first, same.draft == input {
                    return id
                }
                throw LedgerError.mismatchedRetry
            }
            guard let original = try ManualJournal.entries(db, id: id).first else {
                throw LedgerError.unknownEntry
            }
            guard !original.isReversed else { throw LedgerError.alreadyReversed }
            guard original.splitID == nil, !original.isExpenseRecovery else { throw ExpenseError.linked }
            guard original.financing == nil else { throw FinancingError.financed }
            let onlyCategoryChanged =
                original.draft.kind == input.kind
                && original.draft.amountFen == input.amountFen
                && original.draft.accountID == input.accountID
                && original.draft.destinationID == input.destinationID
                && original.draft.channel == input.channel
                && original.draft.memo == input.memo
                && Int64(original.occurredAt.timeIntervalSince1970) == targetSeconds

            if onlyCategoryChanged {
                if original.draft.category == input.category { return original.id }
                guard input.kind == .expense || input.kind == .income else { return original.id }
                let classifyCommand = try LedgerCommand(requestID, date: Date())
                try classifyCommand.start(db, action: "classify")
                let sign = input.kind == .income ? "< 0" : "> 0"
                guard
                    let lineID = try String.fetchOne(
                        db,
                        sql: "SELECT id FROM postings WHERE transaction_id = ? AND amount_minor \(sign) LIMIT 1",
                        arguments: [original.id])
                else { throw LedgerError.inconsistentData }
                try classifyCommand.reclassify(db, line: lineID, name: input.category, kind: input.kind)
                return original.id
            }

            guard original.mergeID == nil else { throw ExpenseError.linked }
            guard original.financedPlanID == nil else { throw FinancingError.financed }
            guard original.refundedFen == 0 else { throw LedgerError.dependentRefund }
            guard !original.fundLinked else { throw FundError.linkedEntry }
            guard original.statementID == nil else { throw CreditError.billedPurchase }
            guard original.linkedBill == nil else { throw PlanningError.linkedExpense }
            guard original.linkedIncome == nil else { throw IncomePlanError.linked }
            guard original.linkedWish == nil else { throw WishError.linked }
            guard original.savingsLinkedFen == 0 else { throw SavingsError.linked }
            let hasSources = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM source_links WHERE transaction_id = ? AND unlinked_by IS NULL)",
                arguments: [original.id])
            guard hasSources != true else { throw LedgerError.inconsistentData }

            let reverseDate = max(Date(), original.occurredAt)
            let reverseCommand = try LedgerCommand(UUID(), date: reverseDate)
            try Self.reverseEntry(db, command: reverseCommand, transactionID: original.id)
            // The editor displays a full path. Retain its actual ID when only
            // the amount, memo or other financial fields have changed.
            var categoryInput = CategoryInput.manual
            if original.kind == input.kind, let detail = original.classification {
                if original.category == input.category, let id = detail.categoryID {
                    categoryInput = .preserving(id)
                } else if input.category == nil && (detail.locked || detail.categoryID != nil) {
                    // A deliberately cleared category stays locked when the entry is replaced.
                    categoryInput = .explicitChoice
                }
            }
            try Self.postEntry(
                db, command: recordCommand, input: input, categoryInput: categoryInput,
                projectID: original.kind == .expense ? original.classification?.projectID : nil)
            try BatchCorrectionQueries.copyMerchant(db, from: original.id, to: recordCommand.id)
            return recordCommand.id
        }
    }

    @discardableResult
    func reverse(transactionID: String, requestID: UUID = UUID(), date: Date = Date()) async throws -> String {
        let command = try LedgerCommand(requestID, date: date)
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let original = try String.fetchOne(
                    db,
                    sql: """
                        SELECT related_id FROM transactions WHERE id = ? AND kind = 'reversal' AND status = 'posted'
                        """, arguments: [command.id])
                guard original == transactionID else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try Self.reverseEntry(db, command: command, transactionID: transactionID)
            return command.id
        }
    }

    static func reverseEntry(
        _ db: Database, command: LedgerCommand, transactionID: String, batch: ImportPostings? = nil
    ) throws {
        guard let original = try ManualJournal.entries(db, id: transactionID).first else {
            throw LedgerError.unknownEntry
        }
        guard !original.isReversed else { throw LedgerError.alreadyReversed }
        guard original.splitID == nil, original.mergeID == nil else { throw ExpenseError.linked }
        guard original.financedPlanID == nil else { throw FinancingError.financed }
        guard original.refundedFen == 0 else { throw LedgerError.dependentRefund }
        if original.hasPendingRefund { throw FundError.pendingRefund }
        guard original.savingsLinkedFen == 0 else { throw SavingsError.linked }
        guard command.seconds >= Int64(original.occurredAt.timeIntervalSince1970) else {
            throw LedgerError.invalidDate
        }
        // Check the latest active payment before undo_of removes it from the schedule.
        if let movement = original.financing {
            try command.prepareFinancingUndo(db, original: original, movement: movement)
        }
        try command.start(db, action: "undo", undoOf: original.id)
        if let recovery = original.recoveryID { try command.releaseRecovery(db, id: recovery) }
        try command.reopenSources(db, transactionID: original.id)
        if let income = original.linkedIncome {
            try command.reopenIncome(db, linkID: income.id, entryID: original.id)
        }
        if original.kind == .expense {
            guard original.statementID == nil else { throw CreditError.billedPurchase }
            if let wish = original.linkedWish {
                try command.reopenWish(db, goal: wish.id, purchase: original.id)
            }
            if !original.historical { try command.cancelUnbilledIfNeeded(db, original: original) }
            try command.reopenBill(db, entryID: original.id)
        }
        // Correct the original business day even if the user crossed a time zone.
        // The actual undo time remains in occurred_at and the operation history.
        try command.reverseLines(db, transactionID: original.id, businessDay: original.businessDay)
        var affectedDay = original.businessDay
        if original.kind == .refund, let expense = original.originalExpenseID {
            guard
                let day = try String.fetchOne(
                    db, sql: "SELECT business_day FROM transactions WHERE id=?", arguments: [expense])
            else { throw LedgerError.inconsistentData }
            affectedDay = day
        }
        try command.post(db, batch: batch, on: affectedDay)
        if let movement = original.financing {
            try command.finishFinancingUndo(db, original: original, movement: movement)
        }
        if original.settlesFund { try FundQueries.reopen(db, original: original, undo: command) }
        if original.kind == .repayment {
            try command.restoreDebtReserves(db, repayment: original.id)
        }
        if batch == nil, original.kind == .expense || original.kind == .repayment || original.kind == .refund {
            _ = try CreditQueries.accounts(db)
        }
    }
}

func cleaned(_ value: String?) -> String? {
    guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

/// Internal accounts are created lazily, never displayed in the user's account picker.
func counterpart(_ db: Database, kind: AccountKind) throws -> String {
    let id = "system.\(kind.rawValue)"
    try db.cachedStatement(
        sql: """
            INSERT INTO accounts(id,name,kind) VALUES (?,?,?) ON CONFLICT(id) DO NOTHING
            """
    ).execute(arguments: [id, kind.rawValue, kind.rawValue])
    return id
}

struct LedgerCommand: Sendable {
    let id: String
    let seconds: Int64
    let day: String

    init(_ request: UUID, date: Date) throws {
        guard date <= Date(), let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)) else {
            throw LedgerError.invalidDate
        }
        id = request.uuidString
        self.seconds = seconds
        day = BusinessDay.local(date)
    }

    func alreadyApplied(_ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM operations WHERE id = ?)", arguments: [id]) == true
    }

    func start(_ db: Database, action: String, undoOf: String? = nil) throws {
        try db.cachedStatement(
            sql: """
                INSERT INTO operations(id,actor,action,created_at,undo_of) VALUES (?,'user',?,?,?)
                """
        ).execute(arguments: [id, action, Int64(Date().timeIntervalSince1970), undoOf])
    }

    func createAccount(_ db: Database, name: String, kind: AccountKind, basis: OpeningBasis) throws {
        try Self.checkName(db, name: name, excluding: id)
        try start(db, action: "record")
        try db.execute(
            sql: "INSERT INTO accounts(id,name,kind,known_from,is_spendable,opening_through) VALUES (?,?,?,?,?,?)",
            arguments: [id, name, kind.rawValue, day, kind.canIncludeInCash, basis == .current ? seconds : nil])
        try db.execute(
            sql:
                "INSERT INTO change_log(operation_id,entity,entity_id,field,new_value) VALUES (?,'accounts',?,'name',?)",
            arguments: [id, id, name])
    }

    static func checkName(_ db: Database, name: String, excluding id: String) throws {
        let duplicate = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM accounts WHERE (is_spendable=1 OR kind IN ('credit_card','pay_later'))
                    AND archived_at IS NULL AND name = ? COLLATE NOCASE AND id <> ?)
                """, arguments: [name, id])
        guard duplicate != true else { throw LedgerError.duplicateName }
    }

    enum AccountTiming { case current, historical, migrationHistory, refund }

    @discardableResult
    func checkAccount(_ account: String, in db: Database, allowCredit: Bool = false, timing: AccountTiming = .current)
        throws -> AccountKind
    {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT known_from, opening_through, kind FROM accounts WHERE id=? AND archived_at IS NULL
                        AND (is_spendable=1 OR (? AND kind IN ('credit_card','pay_later')))
                    """, arguments: [account, allowCredit]),
            let opening: String = row["known_from"], let kind = AccountKind(rawValue: row["kind"])
        else { throw LedgerError.invalidAccount }
        let cutoff: Int64? = row["opening_through"]
        let included = day < opening || (day == opening && cutoff.map { seconds <= $0 } == true)
        if included && (timing == .current || (!kind.canIncludeInCash && timing != .migrationHistory)) {
            throw LedgerError.beforeOpening
        }
        if !included && (timing == .historical || timing == .migrationHistory) { throw ImportError.invalidChoice }
        return kind
    }

    func beginJournal(
        _ db: Database, kind: String, channel: String? = nil, memo: String? = nil, related: String? = nil,
        businessDay: String? = nil
    )
        throws
    {
        try db.cachedStatement(
            sql: """
                INSERT INTO transactions(id,operation_id,kind,business_day,occurred_at,channel,memo,related_id)
                VALUES (?,?,?,?,?,?,?,?)
                """
        ).execute(arguments: [id, id, kind, businessDay ?? day, seconds, channel, memo, related])
    }

    func reverseLines(_ db: Database, transactionID: String, businessDay: String) throws {
        try beginJournal(db, kind: "reversal", related: transactionID, businessDay: businessDay)
        try db.cachedStatement(
            sql: """
                INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component,reverses_id)
                SELECT ? || ':' || id, ?, account_id, -amount_minor, installment_id, component, id
                FROM postings WHERE transaction_id = ?
                """
        ).execute(arguments: [id, id, transactionID])
    }

    @discardableResult
    func insertLine(
        _ db: Database, account: String, amount: Int64, principalFor installment: String? = nil,
        component: String = "principal"
    ) throws
        -> String
    {
        let lineID = UUID().uuidString
        try db.cachedStatement(
            sql: """
                INSERT INTO postings(id,transaction_id,account_id,amount_minor,installment_id,component) VALUES (?,?,?,?,?,?)
                """
        ).execute(arguments: [lineID, id, account, amount, installment, installment == nil ? nil : component])
        return lineID
    }

    func reclassify(
        _ db: Database, line: String, name: String?, kind: EntryKind, source: LedgerStore.CategoryInput = .manual
    ) throws {
        var categoryID: String?
        if case .preserving(let id) = source {
            categoryID = id
        } else if let name {
            let existing = try String.fetchOne(
                db,
                sql: """
                    SELECT id FROM categories WHERE name=? AND kind=? AND parent_id IS NULL AND archived_at IS NULL
                    """, arguments: [name, kind.rawValue])
            let resolved = existing ?? UUID().uuidString
            if existing == nil {
                try db.execute(
                    sql: "INSERT INTO categories(id,name,kind) VALUES (?,?,?)",
                    arguments: [resolved, name, kind.rawValue])
            }
            categoryID = resolved
        }
        try db.cachedStatement(
            sql: """
                INSERT INTO posting_details(posting_id,category_id,manually_locked,operation_id) VALUES (?,?,?,?)
                ON CONFLICT(posting_id) DO UPDATE SET
                    category_id = excluded.category_id,
                    manually_locked = excluded.manually_locked,
                    operation_id = excluded.operation_id
                """
        ).execute(arguments: [line, categoryID, source != .importHint, id])
    }

    func post(_ db: Database, batch: ImportPostings? = nil, on affectedDay: String? = nil) throws {
        try db.cachedStatement(sql: "UPDATE transactions SET status='posted' WHERE id=? AND status='draft'").execute(
            arguments: [id])
        guard db.changesCount == 1 else { throw LedgerError.inconsistentData }
        if let batch {
            batch.include(day: affectedDay ?? day)
            return
        }
        // Reject totals outside Int64 before committing a ledger the app could not read.
        _ = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
        _ = try ManualJournal.spending(db, on: affectedDay ?? day)
    }
}
