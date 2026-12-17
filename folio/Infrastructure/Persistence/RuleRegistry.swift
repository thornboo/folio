import Foundation
import GRDB

/// Only the latest version can authorize a new classification. Quota belongs
/// to the entire lineage, including expired or revoked grants and undone effects.
struct RuleRegistry {
    let versions: [RuleVersion]
    let now: Int64
    let lastAction: Int64

    init(_ db: Database, now: Int64) throws {
        self.now = now
        let cycle = RuleVersion.cycle(at: now)
        let rows = try Row.fetchAll(
            db,
            sql: """
                WITH usage AS (
                    SELECT v.rule_id, max(o.created_at) AS last_action,
                        sum(CASE WHEN r.cycle_start=? THEN r.amount_minor ELSE 0 END) AS used
                    FROM agent_rule_receipts r JOIN agent_rule_versions v ON v.grant_id=r.grant_id
                    JOIN operations o ON o.id=r.request_id GROUP BY v.rule_id
                )
                SELECT v.*, a.name AS account_name, g.granted_at, g.revoked_at,
                    g.max_per_action_minor, g.max_per_cycle_minor,
                    coalesce(parent.name || ' / ', '') || c.name AS category_path,
                    a.archived_at IS NULL AND a.known_from IS NOT NULL
                        AND (a.is_spendable=1 OR a.kind IN ('credit_card','pay_later'))
                        AND c.archived_at IS NULL AND c.kind='expense'
                        AND (c.parent_id IS NULL OR (parent.kind='expense' AND parent.archived_at IS NULL
                            AND parent.parent_id IS NULL))
                        AND v.zone='+08:00' AND h.new_value=l.proof AS available,
                    coalesce(u.used,0) AS used, coalesce(u.last_action,0) AS last_action
                FROM agent_rule_versions v JOIN grants g ON g.id=v.grant_id
                JOIN accounts a ON a.id=v.account_id JOIN categories c ON c.id=v.category_id
                LEFT JOIN categories parent ON parent.id=c.parent_id
                LEFT JOIN v_agent_rule_lineage l ON v.grant_id=l.grant_id
                LEFT JOIN change_log h ON h.operation_id=v.grant_id AND h.entity_id=v.grant_id
                    AND h.entity='agent_rule_versions' AND h.field='proof'
                LEFT JOIN usage u ON u.rule_id=v.rule_id
                WHERE NOT EXISTS (SELECT 1 FROM agent_rule_versions next
                                   WHERE next.rule_id=v.rule_id AND next.revision>v.revision)
                ORDER BY g.granted_at DESC, v.rowid DESC
                """, arguments: [cycle])
        var latest: Int64 = 0
        var seen = Set<String>()
        versions = try rows.map { row in
            guard let provider = StatementSource(rawValue: row["provider"]) else { throw LedgerError.inconsistentData }
            let source = RuleSource(
                accountID: row["account_id"], accountName: row["account_name"], provider: provider,
                scope: row["scope"], merchant: row["merchant"])
            guard seen.insert(source.id).inserted else { throw LedgerError.inconsistentData }
            let granted: Int64 = row["granted_at"]
            let revoked: Int64? = row["revoked_at"]
            latest = max(latest, granted, revoked ?? 0, row["last_action"])
            return try RuleVersion(
                id: row["grant_id"], ruleID: row["rule_id"], revision: row["revision"], binding: row["binding"],
                source: source, category: LedgerCategory(id: row["category_id"], path: row["category_path"]),
                singleFen: row.decode(forColumn: "max_per_action_minor"),
                monthlyFen: row.decode(forColumn: "max_per_cycle_minor"), granted: granted,
                expires: row["expires_at"], revoked: revoked, usedFen: row["used"],
                available: row["available"] ?? false)
        }
        lastAction = latest
    }

    func book(_ snapshot: LedgerSnapshot, scope: RuleScope, clockValid: Bool) -> RuleBook {
        RuleBook(
            snapshot: snapshot, scope: scope, versions: versions, now: now, trusted: clockValid && now >= lastAction)
    }

    /// Re-read all authority, even when a different window is displaying an older plan.
    func enable(_ plan: RulePreview, in db: Database) throws {
        guard now >= lastAction, now >= plan.preparedAt, now < plan.expires, now - plan.preparedAt < 300,
            ContinuousClock.now < plan.deadline, RuleVersion.cycle(at: now) == RuleVersion.cycle(at: plan.preparedAt)
        else { throw AgentFailure.stale }
        let snapshot = try LedgerStore.snapshot(db, on: Date(timeIntervalSince1970: TimeInterval(now)))
        let current = book(snapshot, scope: plan.scope, clockValid: true)
        if let suggestion = plan.suggestion {
            let choices = try CategoryChoice.current(in: db, now: now)
            guard current.suggestions(from: choices, preferencesID: suggestion.preferencesID).contains(suggestion)
            else { throw AgentFailure.stale }
        }
        let fresh = try current.preview(plan.draft, suggestion: plan.suggestion)
        guard fresh.previous == plan.previous, (plan.previous?.revision ?? 0) < Int.max,
            fresh.samples.count == plan.samples.count,
            zip(fresh.samples, plan.samples).allSatisfy({ a, b in
                a.id == b.id && a.entry.amountFen == b.entry.amountFen && a.exclusion == b.exclusion
            })
        else { throw AgentFailure.stale }

        let command = try userOperation(db, at: now)
        if let previous = plan.previous, previous.revoked == nil {
            try revoke(db, version: previous, command: command)
        }
        let draft = plan.draft
        let source = draft.source
        try db.execute(
            sql: """
                INSERT INTO grants(id,action,account_id,max_per_action_minor,max_per_cycle_minor,granted_at)
                VALUES (?,'classify',?,?,?,?)
                """, arguments: [command.id, source.accountID, draft.singleFen, draft.monthlyFen, now])
        try db.execute(
            sql: """
                INSERT INTO agent_rule_versions(
                    grant_id,rule_id,revision,binding,account_id,provider,scope,merchant,category_id,zone,expires_at
                ) VALUES (?,?,?,?,?,?,?,?,?,'+08:00',?)
                """,
            arguments: [
                command.id, plan.previous?.ruleID ?? UUID().uuidString, (plan.previous?.revision ?? 0) + 1,
                plan.scope.binding.uuidString, source.accountID, source.provider.rawValue, source.scope,
                source.merchant, draft.category.id, plan.expires,
            ])
    }

    func pause(_ id: String, binding: UUID, in db: Database) throws {
        guard let current = versions.first(where: { $0.id == id }),
            current.binding == binding.uuidString, current.revoked == nil
        else { throw AgentFailure.stale }
        // A clock correction must never prevent stopping an existing authorization.
        let command = try userOperation(db, at: max(now, lastAction))
        try revoke(db, version: current, command: command)
    }

    private func userOperation(_ db: Database, at time: Int64) throws -> LedgerCommand {
        let command = try LedgerCommand(UUID(), date: Date(timeIntervalSince1970: TimeInterval(now)))
        try db.execute(
            sql: "INSERT INTO operations(id,actor,action,created_at) VALUES (?,'user','plan',?)",
            arguments: [command.id, time])
        return command
    }

    private func revoke(_ db: Database, version: RuleVersion, command: LedgerCommand) throws {
        let time = max(now, lastAction)
        try db.execute(
            sql: "UPDATE grants SET revoked_at=? WHERE id=? AND revoked_at IS NULL AND action='classify'",
            arguments: [time, version.id])
        guard db.changesCount == 1 else { throw AgentFailure.stale }
        try command.log(
            db, entity: "grants", key: version.id, field: "revoked_at", old: nil, new: String(time))
    }
}
