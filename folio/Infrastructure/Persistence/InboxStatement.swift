import Foundation
import GRDB

/// A file approval is bound to one immutable document and one foreground ledger session.
@MainActor
final class InboxStatementPlan: Identifiable {
    let id = UUID()
    let preview: ImportPreview
    let limits: ReceiptLimits
    fileprivate let scope: RuleScope
    fileprivate let issued: Int64
    fileprivate let deadline: ContinuousClock.Instant
    fileprivate var consumed = false

    init(
        preview: ImportPreview, limits: ReceiptLimits, scope: RuleScope, issued: Int64,
        deadline: ContinuousClock.Instant
    ) {
        self.preview = preview
        self.limits = limits
        self.scope = scope
        self.issued = issued
        self.deadline = deadline
    }
}

extension LedgerSession {
    func commitInboxStatement(_ plan: InboxStatementPlan) async throws {
        guard !plan.consumed, .now < plan.deadline else { throw ImportError.stale }
        plan.consumed = true
        let shown = plan.preview
        guard shown.importCount > 0 else { throw ImportError.noChanges }
        let limits = plan.limits
        let deadline = plan.deadline
        let issued = plan.issued
        let requestID = plan.id
        try await withRulePermission(plan.scope) { store, permit in
            try await store.queue.write { db in
                let grant = try permit.claimImport(on: store.queue)
                guard .now < deadline, grant.now >= issued, grant.now < issued + 300 else { throw ImportError.stale }
                let current = try shown.document.inboxPreview(db, limits: limits, scope: grant.scope, now: grant.now)
                guard current.items == shown.items, current.accounts == shown.accounts,
                    current.options == shown.options,
                    current.ruleNotices == shown.ruleNotices
                else { throw ImportError.stale }
                let rules = try LedgerStore.writeImport(
                    db, preview: current, requestID: requestID, grant: current.automaticCount == 0 ? nil : grant)
                let batch = rules.batch
                let accounts = StatementValues.digest(limits.accounts.sorted())
                try batch.log(
                    db, entity: "import_batches", key: batch.id, field: "inbox_statement_limits",
                    new: "\(limits.singleFen)|\(limits.totalFen)|\(accounts)")
                guard .now < deadline else { throw ImportError.stale }
                try permit.finish(started: grant.now, expires: min(issued + 300, rules.expires ?? .max))
            }
        }
    }
}

extension StatementDocument {
    func inboxPreview(_ db: Database, limits: ReceiptLimits, scope: RuleScope, now: Int64) throws
        -> ImportPreview
    {
        let planner = try ImportQueries.planner(db, document: self)
        guard limits.valid, limits.accounts.isSubset(of: Set(planner.accounts.map(\.id))),
            Set(lines.map(\.row)).count == lines.count
        else { throw ImportError.invalidChoice }

        // Keep the full document in both passes so even a non-posting row can expose a conflict.
        let first = try planner.preview(options: .init())
        let oldOrders = Set(
            planner.evidence.compactMap { event in
                event.source == source && event.line.kind != .refund ? event.line.externalID : nil
            })
        var options = ImportOptions()
        var remaining = limits.totalFen
        for item in first.items {
            try Task.checkCancellation()
            let line = item.line
            switch item.decision {
            case .match:
                if !item.settlesNotice || !limits.accounts.contains(item.accountID ?? "") {
                    options.reviewReasons[line.row] = .candidate
                }
            case .review(.overLimit):
                // Deferring an earlier card charge must not promote an unchecked row on the next pass.
                options.reviewReasons[line.row] = .overLimit
            case .post:
                guard line.kind.ordinary == .expense, line.direction == .outgoing, line.reason == nil,
                    !item.historical, item.conflictsWith == nil, !line.dateOnly, line.seconds <= now,
                    line.amountFen > 0, let order = line.externalID, line.identifiedMerchant,
                    RuleSource.identified(line.merchant, provider: source)
                else {
                    options.reviewReasons[line.row] = .manual
                    continue
                }
                // A prior batch may have been undone or imported under a different alias.
                if oldOrders.contains(order) {
                    options.reviewReasons[line.row] = .candidate
                } else if let account = item.accountID, limits.accounts.contains(account),
                    !planner.accounts.contains(where: { $0.id != account && $0.matches(method: line.method) })
                {
                    if line.amountFen <= limits.singleFen, line.amountFen <= remaining {
                        remaining -= line.amountFen
                    } else {
                        options.reviewReasons[line.row] = .imageLimit
                    }
                } else {
                    options.reviewReasons[line.row] = .imageAccount
                }
            default: continue
            }
        }

        var result = try planner.preview(options: options)
        guard result.items.allSatisfy({ !$0.isMatch || $0.settlesNotice }), result.incomeFen == 0,
            result.expenseFen == limits.totalFen - remaining,
            result.items.allSatisfy({ item in
                item.decision != .post
                    || (item.line.kind.ordinary == .expense && item.line.amountFen <= limits.singleFen
                        && limits.accounts.contains(item.accountID ?? ""))
            })
        else { throw ImportError.stale }
        let rules = try RuleRegistry(db, now: now)
        result.ruleNotices = try rules.notices(for: result, binding: scope.binding, in: db)
        if result.automaticCount > 0 { result.ruleScope = scope }
        return result
    }
}
