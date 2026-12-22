import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func trackFunds(
        kind: FundKind, accountID: String, merchant: String, amountFen: Int64, expenseID: String? = nil,
        expectedOn: String? = nil, provider: StatementSource? = nil, order: String? = nil,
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
                    item.orderHash == hash,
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
                    amountFen <= expense.amountFen - expense.refundedFen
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
            try command.start(db, action: "reconcile")
            try db.execute(
                sql: """
                    INSERT INTO fund_items(id,account_id,kind,amount_minor,merchant,started_at,business_day,
                                           expected_on,expense_id,provider,order_hash)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, accountID, kind.rawValue, amountFen, name, command.seconds, command.day,
                    expectedOn, expenseID, provider?.rawValue, hash,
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
                    (prior["kind"] as String) == FundKind.deposit.rawValue
                        ? existingEntryID == nil : transaction == (existingEntryID ?? command.id)
                else { throw LedgerError.mismatchedRetry }
                return transaction
            }
            let item = try FundQueries.open(db, id: id, on: command.day)
            guard amountFen > 0, amountFen <= item.remainingFen else { throw FundError.invalidSettlement }
            if let existingEntryID {
                guard item.kind.reservesFunds || item.kind == .income,
                    let entry = try ManualJournal.entries(db, id: existingEntryID).first,
                    !entry.isReversed, !entry.historical, !entry.fundLinked, entry.draft.accountID == item.accountID,
                    entry.kind == item.kind.entryKind, entry.amountFen == amountFen,
                    entry.businessDay >= item.businessDay, entry.businessDay <= command.day
                else { throw FundError.invalidSettlement }
                try command.start(db, action: "reconcile")
                try FundQueries.release(db, item: item, at: command.seconds)
                try FundQueries.append(
                    db, item: item, command: command, action: .settled, amount: amountFen, transaction: existingEntryID)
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
    fileprivate func moveDeposit(_ db: Database, account: String, cashDelta: Int64) throws {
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
                    SELECT e.*,f.kind FROM fund_events e JOIN fund_items f ON f.id=e.item_id
                    WHERE e.id=? AND e.item_id=? AND e.action=? AND e.amount_minor=?
                    """, arguments: [id, itemID, action.rawValue, amount]),
            !explicitDate || (row["occurred_at"] as Int64) == seconds
        else { throw LedgerError.mismatchedRetry }
        return row
    }
}
