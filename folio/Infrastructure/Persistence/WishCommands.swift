import Foundation
import GRDB

extension LedgerStore {
    @discardableResult
    func addWish(_ input: WishDraft, requestID: UUID = UUID()) async throws -> String {
        let draft = try input.validated()
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            guard try command.beginPlanChange(db, field: "addWish", values: draft.fields) else { return command.id }
            try db.execute(
                sql: """
                    INSERT INTO goals(id,name,target_minor,priority,target_on,product_url,note,cooling_until)
                    VALUES (?,?,?,?,?,?,?,?)
                    """,
                arguments: [
                    command.id, draft.name, draft.targetFen, draft.priority.rawValue, draft.targetDay,
                    draft.productURL, draft.note, draft.coolingSeconds,
                ])
            return command.id
        }
    }

    func editWish(_ wish: Wish, to input: WishDraft, requestID: UUID = UUID()) async throws {
        let draft = try input.validated()
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "editWish", values: wish.identity + draft.fields) else {
                return
            }
            try WishQueries.check(wish, in: db)
            guard wish.status.isOpen else { throw WishError.closed }
            guard draft.targetFen >= wish.reservedFen else { throw WishError.overTarget }
            try db.execute(
                sql: """
                    UPDATE goals SET name=?,target_minor=?,priority=?,target_on=?,product_url=?,note=?,cooling_until=?,
                                     revision=revision+1 WHERE id=?
                    """,
                arguments: [
                    draft.name, draft.targetFen, draft.priority.rawValue, draft.targetDay,
                    draft.productURL, draft.note, draft.coolingSeconds, wish.id,
                ])
            guard db.changesCount == 1 else { throw WishError.stale }
        }
    }

    func setWish(_ wish: Wish, status: WishStatus, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "wishStatus", values: wish.identity + [status.rawValue]) else {
                return
            }
            try WishQueries.check(wish, in: db)
            switch (wish.status, status) {
            case (.watching, .saving), (.paused, .saving), (.saving, .paused), (.cancelled, .watching):
                break
            case (_, .cancelled) where wish.status.isOpen:
                try command.moveWishMoney(db, goal: wish.id, amount: -wish.reservedFen)
            default:
                throw WishError.closed
            }
            try command.updateWish(db, goal: wish.id, status: status)
        }
    }

    /// Positive amounts reserve available room. A release is always permitted for an open wish,
    /// even with an incomplete cash forecast or a living-cost shortfall.
    func adjustWish(_ wish: Wish, by amountFen: Int64, requestID: UUID = UUID(), funding: FundingOffer? = nil)
        async throws
    {
        guard amountFen != 0, amountFen != .min else { throw WishError.invalidAmount }
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "wishMoney", values: wish.identity + [String(amountFen)],
                    action: amountFen > 0 ? "reserve" : "release")
            else { return }
            try WishQueries.check(wish, in: db)
            guard wish.status.isOpen else { throw WishError.closed }
            if let funding {
                try funding.check(wish: wish.id, amountFen: amountFen, in: Self.snapshot(db, on: Date()))
            }
            if amountFen > 0 {
                guard wish.status != .paused else { throw WishError.paused }
                guard amountFen <= wish.remainingFen else { throw WishError.overTarget }
                let plan = try PlanningQueries.plan(db, today: command.day)
                guard plan.projection != nil else { throw WishError.noProjection }
                guard amountFen <= wish.maximumAddition(in: plan) else { throw WishError.insufficientRoom }
            } else if -amountFen > wish.reservedFen {
                throw WishError.overReserved
            }
            try command.updateWish(db, goal: wish.id, status: amountFen > 0 ? .saving : wish.status)
            try command.moveWishMoney(db, goal: wish.id, amount: amountFen)
        }
    }
}

extension LedgerCommand {
    func updateWish(_ db: Database, goal: String, status: WishStatus) throws {
        try db.execute(
            sql: "UPDATE goals SET status=?,revision=revision+1 WHERE id=?", arguments: [status.rawValue, goal])
        guard db.changesCount == 1 else { throw WishError.stale }
    }

    func moveWishMoney(_ db: Database, goal: String, amount: Int64, purchase: String? = nil) throws {
        guard amount != 0 else { return }
        try db.execute(
            sql: """
                INSERT INTO reserve_events(id,operation_id,purpose,goal_id,amount_minor,transaction_id)
                VALUES (?,?,'goal',?,?,?)
                """, arguments: [id + ":goal:" + goal, id, goal, amount, purchase])
    }
}

extension Wish {
    var identity: [String?] { [id, String(revision), String(reservedFen), status.rawValue] }
}

extension WishDraft {
    fileprivate var coolingSeconds: Int64? { coolingUntil.flatMap { Int64(exactly: $0.timeIntervalSince1970) } }
    fileprivate var fields: [String?] {
        [name, String(targetFen), priority.rawValue, targetDay, productURL, note, coolingSeconds.map(String.init)]
    }
}
