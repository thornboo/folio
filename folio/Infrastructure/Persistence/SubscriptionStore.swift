import Foundation
import GRDB

enum SubscriptionQueries {
    static func all(_ db: Database, bills: [PlannedBill]) throws -> [Subscription] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT s.*, c.name, c.amount_minor, c.stop_before IS NOT NULL AS ended
                FROM subscriptions s JOIN cash_commitments c ON c.id=s.series_id
                """)
        guard !rows.isEmpty else { return [] }
        // Reuse the exact schedule used for cash planning, including any overdue bill.
        var next: [String: PlannedBill] = [:]
        for bill in bills {
            if let root = bill.seriesID, next[root] == nil { next[root] = bill }
        }
        return rows.map { row in
            let root: String = row["series_id"]
            let ended: Bool = row["ended"]
            return Subscription(
                id: root, operationID: row["operation_id"], name: row["name"], amountFen: row["amount_minor"],
                autoRenew: row["auto_renew"], reminderDays: row["reminder_days"], stoppedAt: row["stopped_at"],
                seriesStopped: ended, nextBill: ended ? nil : next[root])
        }.sorted { ($0.nextBill?.dueOn ?? "~", $0.id) < ($1.nextBill?.dueOn ?? "~", $1.id) }
    }

    /// A user may also enter the same renewal from the ordinary bill editor.
    /// Check the actual occurrence, including short months and skipped dates.
    static func checkNewBill(
        _ db: Database, name: String, amountFen: Int64, accountID: String?, dueOn: String
    ) throws {
        let roots = try Set(
            String.fetchAll(
                db,
                sql: """
                    SELECT c.id FROM subscriptions s JOIN cash_commitments c ON c.id=s.series_id
                    WHERE c.due_on<=? AND (c.stop_before IS NULL OR c.stop_before>?)
                      AND c.name=? COLLATE NOCASE AND c.amount_minor=?
                      AND (c.account_id IS NULL OR ? IS NULL OR c.account_id=?)
                    """, arguments: [dueOn, dueOn, name, amountFen, accountID, accountID]))
        guard !roots.isEmpty else { return }
        let matches = try PlanningQueries.outstandingBills(db, before: dueOn)
        if matches.contains(where: { $0.dueOn == dueOn && $0.seriesID.map(roots.contains) == true }) {
            throw PlanningError.duplicateRenewal
        }
    }

    static func validate(_ db: Database) throws {
        let invalid = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM subscriptions s WHERE NOT EXISTS (
                        SELECT 1 FROM cash_commitments c JOIN operations o ON o.id=s.operation_id
                        JOIN change_log l ON l.operation_id=o.id AND l.entity='subscriptions'
                            AND l.entity_id=c.id AND l.field='state'
                        WHERE c.id=s.series_id AND c.direction='out' AND c.series_id IS NULL
                            AND c.monthly_day IS NOT NULL AND o.actor='user' AND o.action='plan'
                            AND l.new_value=s.auto_renew || ':' || s.reminder_days || ':' || ifnull(s.stopped_at,'')
                    )
                )
                """)
        guard invalid == false else { throw BackupError.invalid }
    }
}

extension LedgerStore {
    @discardableResult
    func trackSubscription(
        name: String, amountFen: Int64, firstDueOn: String, accountID: String? = nil,
        recurrence: PlanRecurrence = .monthly, anchorDay: Int? = nil, existing: PlannedBill? = nil,
        replacing previous: Subscription? = nil, autoRenew: Bool, reminderDays: Int, requestID: UUID = UUID()
    ) async throws -> String {
        guard let name = cleaned(name), amountFen > 0, recurrence != .once, (0...30).contains(reminderDays),
            let anchor = anchorDay ?? Int(firstDueOn.suffix(2)),
            CreditCycle.closingDay(for: firstDueOn, statementDay: anchor) == firstDueOn
        else { throw PlanningError.invalidBill }
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            var values: [String?] = [
                name, String(amountFen), firstDueOn, accountID, recurrence.rawValue, String(anchor), existing?.id,
                String(autoRenew), String(reminderDays),
            ]
            if let previous {
                values += [previous.id, previous.operationID, previous.nextBill?.id]
            }
            guard try command.beginPlanChange(db, field: "trackSubscription", values: values) else {
                guard
                    let root = try String.fetchOne(
                        db, sql: "SELECT entity_id FROM change_log WHERE operation_id=? AND entity='subscriptions'",
                        arguments: [command.id])
                else { throw LedgerError.inconsistentData }
                return root
            }
            if let previous {
                guard existing == nil, firstDueOn >= command.day, name == previous.name else {
                    throw PlanningError.invalidBill
                }
                try command.endSubscriptionForRevision(db, previous)
            }
            let root: String
            if let existing {
                guard let id = existing.seriesID, existing.name == name, existing.amountFen == amountFen,
                    existing.accountID == accountID, existing.recurrence == recurrence, existing.dueOn == firstDueOn
                else { throw PlanningError.staleBill }
                try command.prepareBill(db, bill: existing, materialize: false)
                root = id
            } else {
                // A paid or skipped first occurrence still owns its future dates.
                let matches = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id,stop_before,due_on,monthly_day,ifnull(repeat_unit,'monthly') AS unit FROM cash_commitments
                        WHERE direction='out' AND series_id IS NULL
                            AND (stop_before IS NULL OR stop_before>?)
                            AND (monthly_day IS NOT NULL OR (due_on=? AND cancelled_at IS NULL AND settled_by IS NULL))
                            AND name=? COLLATE NOCASE AND amount_minor=?
                            AND (account_id IS NULL OR ? IS NULL OR account_id=?)
                            AND id IS NOT ?
                        """, arguments: [firstDueOn, firstDueOn, name, amountFen, accountID, accountID, previous?.id])
                if let match = matches.first {
                    guard previous == nil else { throw PlanningError.duplicateRenewal }
                    guard matches.count == 1, match["unit"] as String == recurrence.rawValue,
                        (match["monthly_day"] as Int?) != nil,
                        (match["stop_before"] as String?) == nil
                    else { throw PlanningError.staleBill }
                    root = match["id"]
                    if match["due_on"] as String != firstDueOn {
                        let next = try PlanningQueries.outstandingBills(db, before: "0001-01-01")
                        guard next.contains(where: { $0.seriesID == root && $0.dueOn == firstDueOn }) else {
                            throw PlanningError.staleBill
                        }
                    }
                } else {
                    try command.insertBill(
                        db, name: name, amountFen: amountFen, dueOn: firstDueOn, accountID: accountID,
                        anchor: anchor, unit: recurrence == .monthly ? nil : recurrence.rawValue)
                    root = command.id
                }
            }
            try db.execute(
                sql: """
                    INSERT INTO subscriptions(series_id,operation_id,auto_renew,reminder_days)
                    SELECT id,?,?,? FROM cash_commitments WHERE id=? AND stop_before IS NULL
                    ON CONFLICT(series_id) DO UPDATE SET operation_id=excluded.operation_id,
                        auto_renew=excluded.auto_renew,reminder_days=excluded.reminder_days,stopped_at=NULL
                    WHERE subscriptions.stopped_at IS NOT NULL
                    """, arguments: [command.id, autoRenew, reminderDays, root])
            try command.logSubscription(db, root: root)
            return root
        }
    }

    enum SubscriptionChange: Sendable {
        case settings(autoRenew: Bool, reminderDays: Int)
        case stop(stopBills: Bool)
    }

    func changeSubscription(_ item: Subscription, to change: SubscriptionChange, requestID: UUID = UUID()) async throws
    {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            let (renew, days, stopBills): (Bool, Int, Bool?)
            switch change {
            case .settings(let enabled, let lead): (renew, days, stopBills) = (enabled, lead, nil)
            case .stop(let stop): (renew, days, stopBills) = (item.autoRenew, item.reminderDays, stop)
            }
            guard (0...30).contains(days) else { throw PlanningError.invalidBill }
            let fields: [String?] = [
                item.id, item.operationID, String(renew), String(days), stopBills.map(String.init),
            ]
            guard try command.beginPlanChange(db, field: "changeSubscription", values: fields) else { return }
            guard
                let start = try String.fetchOne(
                    db, sql: "SELECT due_on FROM cash_commitments WHERE id=? AND stop_before IS NULL",
                    arguments: [item.id])
            else { throw PlanningError.staleBill }
            try db.execute(
                sql: """
                    UPDATE subscriptions SET operation_id=?,auto_renew=?,reminder_days=?,stopped_at=?
                    WHERE series_id=? AND operation_id=? AND stopped_at IS NULL
                    """,
                arguments: [
                    command.id, renew, days, stopBills == nil ? nil : command.seconds, item.id, item.operationID,
                ])
            try command.logSubscription(db, root: item.id)
            if stopBills == true {
                try command.stopBillSeries(db, root: item.id, before: max(start, command.day))
            }
        }
    }
}

extension LedgerCommand {
    /// Close only the unpaid tail. Never rewrite a historical price or
    /// silently replace an occurrence that was paid or skipped in advance.
    fileprivate func endSubscriptionForRevision(_ db: Database, _ item: Subscription) throws {
        guard let next = item.nextBill, item.isActive, next.dueOn >= day, next.seriesID == item.id,
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM subscriptions s JOIN cash_commitments c ON c.id=s.series_id
                        WHERE s.series_id=? AND s.operation_id=? AND s.stopped_at IS NULL AND c.stop_before IS NULL
                          AND NOT EXISTS (SELECT 1 FROM cash_commitments WHERE series_id=s.series_id AND due_on>?)
                    )
                    """, arguments: [item.id, item.operationID, next.dueOn]) == true,
            try PlanningQueries.outstandingBills(db, before: "0001-01-01").contains(next)
        else { throw PlanningError.staleBill }
        try stopBillSeries(db, root: item.id, before: next.dueOn)
    }

    fileprivate func logSubscription(_ db: Database, root: String) throws {
        guard db.changesCount == 1,
            let state = try String.fetchOne(
                db,
                sql: """
                    SELECT auto_renew || ':' || reminder_days || ':' || ifnull(stopped_at,'')
                    FROM subscriptions WHERE series_id=? AND operation_id=?
                    """, arguments: [root, id])
        else { throw PlanningError.staleBill }
        try log(db, entity: "subscriptions", key: root, field: "state", new: state)
    }
}
