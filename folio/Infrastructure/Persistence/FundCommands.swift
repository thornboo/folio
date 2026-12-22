import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func trackFunds(
        kind: FundKind, accountID: String, merchant: String, amountFen: Int64, expenseID: String? = nil,
        expectedOn: String? = nil, provider: StatementSource? = nil, order: String? = nil,
        bill: PlannedBill? = nil,
        requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        guard let name = cleaned(merchant), name.unicodeScalars.count <= 80, !name.contains("\0"),
            amountFen > 0, (kind == .refund) == (expenseID != nil)
        else { throw FundError.invalidItem }
        if let expectedOn, expectedOn < command.day || CreditCycle.date(expectedOn) == nil {
            throw LedgerError.invalidDate
        }
        let reference = cleaned(order)
        let hash = reference.flatMap(StatementValues.externalID)
        guard (provider == nil) == (reference == nil), reference == nil || hash != nil && kind != .deposit
        else { throw FundError.invalidOrder }
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                guard let item = try FundQueries.items(db, id: command.id).first,
                    item.kind == kind, item.accountID == accountID, item.merchant == name, item.amountFen == amountFen,
                    item.expenseID == expenseID, item.expectedOn == expectedOn, item.provider == provider,
                    item.orderHash == hash, item.billID == bill?.id,
                    date == nil || Int64(item.startedAt.timeIntervalSince1970) == command.seconds
                else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            let account = try command.checkAccount(
                accountID, in: db, allowCredit: kind.reservesFunds || kind == .refund)
            if let expenseID {
                guard let expense = try ManualJournal.entries(db, id: expenseID).first,
                    expense.kind == .expense, !expense.isReversed, !expense.historical,
                    expense.draft.accountID == accountID, command.day >= expense.businessDay,
                    command.seconds >= Int64(expense.occurredAt.timeIntervalSince1970),
                    amountFen <= expense.recoverableRefundFen
                else { throw CreditError.invalidRefund }
                guard try FundQueries.refundID(db, expense: expenseID) == nil else { throw FundError.pendingRefund }
            } else if kind.reservesFunds || kind == .deposit {
                if account.isCredit {
                    let card = try CreditQueries.account(accountID, in: db)
                    if let capacity = card.purchaseCapacityFen, capacity < amountFen { throw CreditError.overLimit }
                    _ = try sumFen(card.heldFen, amountFen)
                } else {
                    guard let cash = try Self.cashAccounts(db, matching: accountID).first,
                        amountFen <= cash.availableToPayFen
                    else { throw FundError.insufficientFunds }
                }
            }
            if let provider, let hash {
                try FundQueries.checkReference(db, provider: provider, hash: hash, kind: kind)
            }
            if let bill {
                guard kind == .expense, bill.amountFen == amountFen,
                    bill.accountID == nil || bill.accountID == accountID
                else { throw PlanningError.unmatchedExpense }
                try command.prepareBill(db, bill: bill)
            }
            try command.start(db, action: "reconcile")
            try db.execute(
                sql: """
                    INSERT INTO fund_items(id,account_id,kind,amount_minor,merchant,started_at,business_day,
                                           expected_on,expense_id,provider,order_hash,bill_id)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, accountID, kind.rawValue, amountFen, name, command.seconds, command.day,
                    expectedOn, expenseID, provider?.rawValue, hash, bill?.id,
                ])
            if kind.reservesFunds {
                try db.execute(
                    sql: "INSERT INTO holds(id,account_id,amount_minor,started_at) VALUES (?,?,?,?)",
                    arguments: [command.id, accountID, amountFen, command.seconds])
            } else if kind == .deposit {
                try command.moveDeposit(db, account: accountID, cashDelta: -amountFen)
            }
            return command.id
        }
    }

    @discardableResult
    func updateFund(id: String, action: FundAction, requestID: UUID = UUID(), date: Date? = nil)
        async throws -> String
    {
        let command = try LedgerCommand(requestID, date: date ?? Date())
        guard action != .settled else { throw FundError.invalidTransition }
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                try command.checkFundRetry(db, id: id, action: action, explicitDate: date != nil)
                return command.id
            }
            let item = try FundQueries.open(db, id: id, on: command.day)
            try command.start(db, action: "reconcile")
            switch action {
            case .processing:
                guard [.hold, .preauthorization, .refund].contains(item.kind), !item.isProcessing, item.settledFen == 0
                else { throw FundError.invalidTransition }
            case .released:
                guard item.kind != .refund else { throw FundError.invalidTransition }
                try FundQueries.release(db, item: item, at: command.seconds)
                if item.kind == .deposit {
                    try command.moveDeposit(db, account: item.accountID, cashDelta: item.amountFen)
                }
            case .failed:
                guard item.kind == .refund else { throw FundError.invalidTransition }
            case .settled: throw FundError.invalidTransition
            }
            try FundQueries.append(db, item: item, command: command, action: action)
            return command.id
        }
    }

    /// Return the real transaction ID, whether created now or linked to an earlier booking.
    @discardableResult
    func settleFund(
        id: String, amountFen: Int64, existingEntryID: String? = nil,
        requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        let occurrence = date ?? Date()
        let command = try LedgerCommand(requestID, date: occurrence)
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let prior = try command.checkFundRetry(
                    db, id: id, action: .settled, explicitDate: date != nil, amount: amountFen)
                guard let transaction = prior["transaction_id"] as String?,
                    (prior["linked_existing"] as Bool) == (existingEntryID != nil),
                    existingEntryID == nil || transaction == existingEntryID
                else { throw LedgerError.mismatchedRetry }
                return transaction
            }
            let item = try FundQueries.open(db, id: id, on: command.day)
            guard item.accepts(amountFen) else { throw FundError.invalidSettlement }
            if let existingEntryID {
                guard let entry = try ManualJournal.entries(db, id: existingEntryID).first else {
                    throw FundError.invalidSettlement
                }
                try command.attachFund(db, item: item, entry: entry, amount: amountFen)
                return existingEntryID
            }
            if let expense = item.expenseID {
                guard let original = try ManualJournal.entries(db, id: expense).first else {
                    throw LedgerError.unknownEntry
                }
                try Self.postRefund(db, command: command, original: original, amountFen: amountFen, trackingID: id)
                return command.id
            }
            try FundQueries.release(db, item: item, at: command.seconds)
            let posting: LedgerCommand
            if item.kind == .deposit {
                // Clear the whole deposit; only the amount retained by the merchant is a purchase.
                try command.start(db, action: "reconcile")
                try command.moveDeposit(db, account: item.accountID, cashDelta: item.amountFen)
                posting = try LedgerCommand(UUID(), date: occurrence)
            } else {
                posting = command
            }
            let draft = EntryDraft(
                kind: item.kind.entryKind, amountFen: amountFen, accountID: item.accountID,
                channel: item.provider?.name, memo: item.merchant)
            try Self.postEntry(db, command: posting, input: draft)
            try FundQueries.append(
                db, item: item, command: command, action: .settled, amount: amountFen, transaction: posting.id)
            return posting.id
        }
    }
}

extension LedgerCommand {
    func attachFund(_ db: Database, item: FundItem, entry: LedgerEntry, amount: Int64) throws {
        guard item.kind != .refund, item.accepts(amount),
            item.billID == nil || (entry.linkedBill == nil && entry.linkedWish == nil),
            !entry.isReversed, !entry.historical, !entry.settlesFund, !entry.hasExpenseArrangement,
            entry.draft.accountID == item.accountID,
            entry.kind == item.kind.entryKind, entry.amountFen == amount,
            entry.businessDay >= item.businessDay, entry.businessDay <= day
        else { throw FundError.invalidSettlement }
        try start(db, action: "reconcile")
        try FundQueries.release(db, item: item, at: seconds)
        if item.kind == .deposit {
            try moveDeposit(db, account: item.accountID, cashDelta: item.amountFen)
        }
        try FundQueries.append(
            db, item: item, command: self, action: .settled, amount: amount, transaction: entry.id, linkedExisting: true
        )
    }

    func moveDeposit(_ db: Database, account: String, cashDelta: Int64) throws {
        try checkAccount(account, in: db)
        try beginJournal(db, kind: "transfer", memo: cashDelta < 0 ? "支付押金" : "结清押金")
        try insertLine(db, account: account, amount: cashDelta)
        try insertLine(db, account: counterpart(db, kind: .suspense), amount: -cashDelta)
        try post(db)
    }

    @discardableResult
    fileprivate func checkFundRetry(
        _ db: Database, id itemID: String, action: FundAction, explicitDate: Bool, amount: Int64 = 0
    ) throws -> Row {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT e.* FROM fund_events e
                    WHERE e.id=? AND e.item_id=? AND e.action=? AND e.amount_minor=?
                    """, arguments: [id, itemID, action.rawValue, amount]),
            !explicitDate || (row["occurred_at"] as Int64) == seconds
        else { throw LedgerError.mismatchedRetry }
        return row
    }
}
