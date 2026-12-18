import Foundation
import GRDB

extension RuleRegistry {
    /// Predict in file order, just as the importer posts rows. The source ID is
    /// never reusable, even after its old batch has been explicitly undone.
    func notices(for preview: ImportPreview, binding: UUID, in db: Database) throws -> [Int: ImportRuleNotice] {
        guard lastAction <= now else { return [:] }
        let active = versions.filter { $0.status(at: now, binding: binding, trusted: true) == .active }
        guard !active.isEmpty else { return [:] }
        let bySource = Dictionary(uniqueKeysWithValues: active.map { ($0.source.id, $0) })
        var remaining = Dictionary(uniqueKeysWithValues: active.map { ($0.id, max(0, $0.monthlyFen - $0.usedFen)) })
        let cycle = RuleVersion.cycle(at: now)
        var notices = [Int: ImportRuleNotice]()
        for item in preview.items where item.decision == .post {
            let line = item.line
            guard !item.historical, let accountID = item.accountID, item.conflictsWith == nil,
                line.kind.ordinary == .expense, line.direction == .outgoing, line.reason == nil,
                line.identifiedMerchant, !line.dateOnly, line.externalID != nil, line.amountFen > 0,
                preview.options.categories[line.row] == nil,
                RuleSource.identified(line.merchant, provider: preview.document.source)
            else { continue }
            let key = RuleSource.key(accountID, preview.document.source, preview.document.scope, line.merchant)
            guard let rule = bySource[key], let available = remaining[rule.id] else { continue }
            let exclusion: String?
            if item.category != nil {
                exclusion = "已有分类"
            } else if line.seconds <= rule.granted || line.seconds > now {
                exclusion = "不在授权时段"
            } else if line.amountFen > rule.singleFen {
                exclusion = "超过单笔上限"
            } else if line.amountFen > available {
                exclusion = "超过本月可用额度"
            } else if try String.fetchOne(db, sql: "SELECT id FROM source_events WHERE id=?", arguments: [line.id])
                != nil
            {
                exclusion = "曾经导入过"
            } else {
                exclusion = nil
                remaining[rule.id] = available - line.amountFen
            }
            notices[line.row] = ImportRuleNotice(
                grantID: rule.id, category: rule.category, cycle: cycle, exclusion: exclusion)
        }
        return notices
    }
}

/// Created and consumed inside the import transaction. No automatic permission
/// is inferred from saved categories, a model response, or a background replay.
struct ImportRulePlan {
    let batch: LedgerCommand
    let expires: Int64?
    private let matches: [Int: ImportRuleNotice]

    init(
        _ db: Database, requestID: UUID, current: ImportPreview, shown: ImportPreview,
        grant: RulePermit.ImportGrant?, postingTime: Int64? = nil
    ) throws {
        if let grant {
            guard shown.ruleScope == grant.scope, shown.automaticCount > 0 else { throw ImportError.stale }
            let now = grant.now
            let registry = try RuleRegistry(db, now: now)
            let notices = try registry.notices(for: current, binding: grant.scope.binding, in: db)
            guard notices == shown.ruleNotices else { throw ImportError.stale }
            matches = notices.filter { $0.value.applies }
            let grants = Set(matches.values.map(\.grantID))
            guard let end = registry.versions.lazy.filter({ grants.contains($0.id) }).map(\.expires).min()
            else { throw ImportError.stale }
            expires = end
            batch = try LedgerCommand(requestID, date: Date(timeIntervalSince1970: TimeInterval(now)))
        } else {
            guard shown.automaticCount == 0 else { throw ImportError.stale }
            // Use the same execution instant for the quota and the audit even
            // when the expense has no independent automatic category rule.
            let date = postingTime.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
            batch = try LedgerCommand(requestID, date: date)
            matches = [:]
            expires = nil
        }
    }

    func classify(_ db: Database, item: ImportProposal, transaction: String) throws {
        guard let match = matches[item.line.row] else { return }
        try Task.checkCancellation()
        guard let entry = try ManualJournal.entries(db, id: transaction).first,
            let detail = entry.classification, entry.amountFen == item.line.amountFen,
            entry.draft.accountID == item.accountID, !detail.locked, detail.categoryID == nil
        else { throw ImportError.stale }
        let source = try ImportQueries.newEvidence(db, transaction: transaction, batch: batch.id)
        guard source.id == item.line.id, source.line.identifiedMerchant, source.state == "accepted"
        else { throw ImportError.stale }

        let command = try LedgerCommand(UUID(), date: Date(timeIntervalSince1970: TimeInterval(batch.seconds)))
        try AgentClassification.applyRule(
            db, command: command, entry: entry, category: match.category, grantID: match.grantID)
        try db.execute(
            sql: """
                INSERT INTO agent_rule_receipts(
                    request_id,grant_id,transaction_id,source_id,posting_id,category_id,cycle_start,
                    amount_minor,source_snapshot
                ) VALUES(?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                command.id, match.grantID, transaction, source.id, detail.postingID, match.category.id,
                match.cycle, entry.amountFen, AgentDigest.evidence(entry, links: [source]),
            ])
    }
}
