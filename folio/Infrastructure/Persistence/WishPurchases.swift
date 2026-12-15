import Foundation
import GRDB

extension LedgerStore {
    /// Record an actual purchase, never initiate payment. The same transaction posts the
    /// expense, associates the wish, and releases or converts the original savings.
    @discardableResult
    func recordWishPurchase(
        _ wish: Wish, from accountID: String, amountFen: Int64, channel: String? = nil, category: String? = "购物",
        requestID: UUID = UUID(), date: Date? = nil
    ) async throws -> String {
        guard amountFen > 0 else { throw WishError.invalidAmount }
        let command = try LedgerCommand(requestID, date: date ?? Date())
        let draft = EntryDraft(
            kind: .expense, amountFen: amountFen, accountID: accountID,
            channel: cleaned(channel), memo: wish.draft.name, category: cleaned(category))
        let fields =
            wish.identity + [
                accountID, String(amountFen), draft.channel, draft.category,
                date == nil ? nil : String(command.seconds),
            ]
        let request = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        return try await queue.write { db in
            if try command.alreadyApplied(db) {
                let prior = try String.fetchOne(
                    db,
                    sql: """
                        SELECT new_value FROM change_log WHERE operation_id=? AND entity='goals' AND entity_id=? AND field='purchase'
                        """, arguments: [command.id, wish.id])
                guard prior == request else { throw LedgerError.mismatchedRetry }
                return command.id
            }
            try command.checkPurchase(db, wish: wish)
            let funding = try command.checkAccount(accountID, in: db, allowCredit: true)
            if !funding.isCredit {
                guard let payer = try Self.cashAccounts(db, matching: accountID).first,
                    payer.availableToPayFen >= amountFen
                else { throw PlanningError.insufficientBalance }
            }
            try Self.postEntry(db, command: command, input: draft)
            try command.completeWish(db, wish: wish, purchase: command.id)
            try command.log(db, entity: "goals", key: wish.id, field: "purchase", new: request)
            return command.id
        }
    }

    /// Adopt the chosen journal as-is. Matching a price or merchant is never sufficient on its own.
    func linkWish(
        _ wish: Wish, to entryID: String, amountFen: Int64? = nil, requestID: UUID = UUID()
    ) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        let price = amountFen ?? wish.draft.targetFen
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "linkWish", values: wish.identity + [entryID, String(price)])
            else {
                return
            }
            try command.checkPurchase(db, wish: wish)
            guard let entry = try ManualJournal.entries(db, id: entryID).first, entry.canCompleteWish(priceFen: price)
            else { throw WishError.invalidPurchase }
            try command.completeWish(db, wish: wish, purchase: entryID)
        }
    }

    func unlinkWish(_ wish: Wish, requestID: UUID = UUID()) async throws {
        guard let purchase = wish.purchaseID, wish.status == .achieved else { throw WishError.invalidPurchase }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "unlinkWish", values: wish.identity + [purchase]) else {
                return
            }
            try WishQueries.check(wish, in: db)
            try command.reopenWish(db, goal: wish.id, purchase: purchase)
        }
    }
}

extension LedgerCommand {
    fileprivate func checkPurchase(_ db: Database, wish: Wish) throws {
        try WishQueries.check(wish, in: db)
        guard wish.status.isOpen else { throw WishError.closed }
        guard !wish.cooling(at: Date()) else { throw WishError.cooling }
    }

    fileprivate func completeWish(_ db: Database, wish: Wish, purchase: String) throws {
        // A previously imported credit purchase may already have been partially or fully repaid.
        let principal =
            try Int64.fetchOne(
                db,
                sql: """
                    SELECT principal_minor FROM v_installment_balances
                    WHERE installment_id=? AND plan_id=? AND direction='out'
                    """, arguments: [purchase, purchase]) ?? 0
        let converted = min(wish.reservedFen, principal)
        if converted > 0 {
            guard try Self.debtEarmark(db, purchase: purchase) == 0 else { throw WishError.linked }
        }
        try db.execute(
            sql: """
                INSERT INTO goal_purchases(operation_id,goal_id,transaction_id,prior_status,released_minor,converted_minor)
                VALUES (?,?,?,?,?,?)
                """, arguments: [id, wish.id, purchase, wish.status.rawValue, wish.reservedFen, converted])
        try moveWishMoney(db, goal: wish.id, amount: -wish.reservedFen, purchase: purchase)
        try moveToDebt(db, purchase: purchase, amount: converted)
        try updateWish(db, goal: wish.id, status: .achieved)
    }

    /// Unlinking keeps the actual expense. Reversing an expense calls this first, then restores
    /// account balances and cancels its unbilled installment in the same transaction.
    func reopenWish(_ db: Database, goal: String, purchase: String) throws {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT * FROM goal_purchases WHERE goal_id=? AND transaction_id=? AND unlinked_by IS NULL
                    """, arguments: [goal, purchase]), let status = WishStatus(rawValue: row["prior_status"])
        else { throw WishError.stale }
        let converted: Int64 = row["converted_minor"]
        let released: Int64 = row["released_minor"]
        if converted > 0 {
            guard try Self.debtEarmark(db, purchase: purchase) == converted else { throw WishError.repaymentUsed }
        }
        try db.execute(
            sql: """
                UPDATE goal_purchases SET unlinked_by=? WHERE goal_id=? AND transaction_id=? AND unlinked_by IS NULL
                """, arguments: [id, goal, purchase])
        guard db.changesCount == 1 else { throw WishError.stale }
        try moveToDebt(db, purchase: purchase, amount: -converted)
        // The existing reserve guard only permits funding an actively saving wish.
        try updateWish(db, goal: goal, status: released > 0 ? .saving : status)
        try moveWishMoney(db, goal: goal, amount: released, purchase: purchase)
        if released > 0, status == .paused { try updateWish(db, goal: goal, status: .paused) }
    }

    private static func debtEarmark(_ db: Database, purchase: String) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT reserved_minor FROM v_reserves WHERE plan_id=?", arguments: [purchase]) ?? 0
    }

    private func moveToDebt(_ db: Database, purchase: String, amount: Int64) throws {
        guard amount != 0 else { return }
        try db.execute(
            sql: """
                INSERT INTO reserve_events(id,operation_id,purpose,plan_id,amount_minor,transaction_id)
                VALUES (?,?,'debt',?,?,?)
                """, arguments: [id + ":debt:" + purchase, id, purchase, amount, purchase])
    }
}
