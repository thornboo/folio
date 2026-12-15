import Foundation
import GRDB

enum WishQueries {
    static func all(_ db: Database, id: String? = nil, history: Bool = true) throws -> [Wish] {
        var changes: [String: [Wish.Change]] = [:]
        if history {
            let events = try Row.fetchAll(
                db,
                sql: """
                    SELECT r.id, r.goal_id, r.amount_minor, r.transaction_id, o.created_at
                    FROM reserve_events r JOIN operations o ON o.id=r.operation_id
                    WHERE r.purpose='goal' AND (? IS NULL OR r.goal_id=?)
                    ORDER BY r.rowid DESC
                    """, arguments: [id, id])
            for event in events {
                let seconds: Int64 = event["created_at"]
                changes[event["goal_id"], default: []].append(
                    .init(
                        id: event["id"], date: Date(timeIntervalSince1970: TimeInterval(seconds)),
                        amountFen: event["amount_minor"], purchaseID: event["transaction_id"]))
            }
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT g.*, coalesce(r.reserved_minor,0) AS reserved, w.transaction_id,
                       coalesce(w.released_minor,0) AS released, coalesce(w.converted_minor,0) AS converted
                FROM goals g LEFT JOIN v_reserves r ON r.goal_id=g.id
                LEFT JOIN goal_purchases w ON w.goal_id=g.id AND w.unlinked_by IS NULL
                WHERE ? IS NULL OR g.id=? ORDER BY g.rowid DESC
                """, arguments: [id, id])
        return try rows.map { row in
            let id: String = row["id"]
            let target: Int64 = row["target_minor"]
            let reserved: Int64 = row["reserved"]
            guard let priority = WishPriority(rawValue: row["priority"]),
                let status = WishStatus(rawValue: row["status"]), target > 0, (0...target).contains(reserved),
                reserved == 0 || status == .saving || status == .paused
            else { throw LedgerError.inconsistentData }
            let until: Int64? = row["cooling_until"]
            let draft = WishDraft(
                name: row["name"], targetFen: target, priority: priority, targetDay: row["target_on"],
                productURL: row["product_url"], note: row["note"],
                coolingUntil: until.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            return Wish(
                id: id, draft: draft, status: status, reservedFen: reserved, revision: row["revision"],
                purchaseID: row["transaction_id"], releasedFen: row["released"],
                convertedFen: row["converted"], changes: changes[id] ?? [])
        }.sorted(by: Wish.ordered)
    }

    static func check(_ wish: Wish, in db: Database) throws {
        guard let latest = try all(db, id: wish.id, history: false).first,
            latest.revision == wish.revision, latest.draft == wish.draft, latest.reservedFen == wish.reservedFen,
            latest.status == wish.status, latest.purchaseID == wish.purchaseID
        else { throw WishError.stale }
    }

    /// Repeat the projection inside the same write transaction that spends its room.
    static func plan(_ db: Database, today: String) throws -> CashPlan {
        let cash = try Int64.fetchOne(db, sql: "SELECT cash_minor FROM v_available_cash")
        return try PlanningQueries.plan(
            db, today: today, cash: cash, accounts: LedgerStore.cashAccounts(db), entries: ManualJournal.entries(db))
    }
}
