import Foundation
import GRDB

extension ReceiptBatch {
    /// A digest is a replay guard, never a platform number. Undo permits a fresh
    /// manual review, but cannot silently re-authorize an old automatic entry.
    func plan(in db: Database, now: Int64) throws -> ReceiptPlan {
        try Task.checkCancellation()
        guard valid else { throw ImportError.stale }
        let history = try Row.fetchAll(
            db,
            sql: """
                SELECT h.new_value AS digest, b.undone_by IS NULL AS active
                FROM change_log h JOIN import_batches b ON b.id=h.operation_id
                WHERE h.entity='source_events' AND h.field='receipt_digest' AND h.new_value IS NOT NULL
                """)
        var seen = Set(
            history.compactMap { row -> String? in
                let active: Bool = row["active"]
                return active ? row["digest"] : nil
            })
        let old = Set(history.map { $0["digest"] as String })
        var repeated = Set<Int>()
        let selected = rows.filter { draft in
            guard !draft.skipped else { return false }
            guard seen.insert(draft.fingerprint).inserted else {
                repeated.insert(draft.id)
                return false
            }
            return true
        }
        let inputs = try selected.map { try $0.line(scope: accountScope) }
        let drafts = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        let sources = selected.map(\.reading.source)
        var plans = [(planner: ImportPlanner, preview: ImportPreview)]()
        for source in StatementSource.allCases where sources.contains(source) {
            let lines = inputs.filter { drafts[$0.row]?.reading.source == source }
            let document = StatementDocument(
                source: source, scope: accountScope, lines: lines, skipped: [], fromImage: true)
            let planner = try ImportQueries.planner(db, document: document)
            var options = ImportOptions()
            for line in lines {
                guard let draft = drafts[line.row] else { throw ImportError.invalidChoice }
                options.rowAccounts[line.row] = draft.accountID
                options.categories[line.row] = draft.category
                if draft.deferred { options.deferred.insert(line.row) }
                if let reason = review(
                    draft, line: line, siblings: inputs, byRow: drafts, planner: planner,
                    reimport: old.contains(draft.fingerprint))
                {
                    options.reviewReasons[line.row] = reason
                }
            }
            plans.append((planner, try planner.preview(options: options)))
        }

        // Budget both the selected batch and the credit still available to a
        // card in the order shown to the user, not the order of the providers.
        let proposed = plans.flatMap(\.preview.items).sorted { $0.id < $1.id }
        var remaining = limits?.totalFen ?? Int64.max
        var cards = [String: Int64]()
        let accounts = plans.first?.planner.accounts ?? []
        for account in accounts { cards[account.id] = account.availableCredit }
        var checks: [Int: ImportReason] = [:]
        for item in proposed {
            if item.isMatch, limits != nil {
                checks[item.id] = .candidate
                continue
            }
            guard item.decision == .post, let account = item.accountID else { continue }
            let amount = item.line.amountFen
            if let limits {
                guard drafts[item.id]?.verified == true else { throw ImportError.invalidChoice }
                // A previous manual override is not permission to ignore a
                // different, explicitly named account on this receipt.
                guard limits.accounts.contains(account),
                    !accounts.contains(where: { $0.id != account && $0.matches(method: item.line.method) })
                else {
                    checks[item.id] = .imageAccount
                    continue
                }
                guard amount <= limits.singleFen, amount <= remaining else {
                    checks[item.id] = .imageLimit
                    continue
                }
            }
            if let left = cards[account] {
                guard amount <= left else {
                    checks[item.id] = .overLimit
                    continue
                }
                cards[account] = left - amount
            }
            remaining -= amount
        }
        let rules = try RuleRegistry(db, now: now)
        var groups = [ImportPreview]()
        for (planner, first) in plans {
            var options = first.options
            for item in first.items {
                if let reason = checks[item.id] { options.reviewReasons[item.id] = reason }
                // Removing a prior over-budget payment cannot promote another
                // line that did not go through the global account/limit check.
                if case .review(.overLimit) = item.decision { options.reviewReasons[item.id] = .overLimit }
            }
            var shown = try planner.preview(options: options)
            shown.ruleNotices = try rules.notices(for: shown, binding: scope.binding, in: db)
            if shown.automaticCount > 0 { shown.ruleScope = scope }
            groups.append(shown)
        }
        let result = ReceiptPlan(batch: self, groups: groups, repeated: repeated)
        if let limits {
            guard result.matches == 0, result.incomeFen == 0, result.expenseFen <= limits.totalFen,
                result.items.filter({ $0.decision == .post }).allSatisfy({
                    drafts[$0.id]?.verified == true && $0.line.amountFen <= limits.singleFen
                        && limits.accounts.contains($0.accountID ?? "")
                })
            else { throw ImportError.stale }
        }
        return result
    }

    private func review(
        _ draft: ReceiptDraft, line: StatementLine, siblings: [StatementLine], byRow: [Int: ReceiptDraft],
        planner: ImportPlanner, reimport: Bool
    ) -> ImportReason? {
        guard line.kind.ordinary != nil, line.reason == nil else { return nil }
        let paired = siblings.contains {
            line.resemblesReceipt($0)
                || (byRow[$0.row]?.reading.source != draft.reading.source
                    && $0.day == line.day && $0.amountFen == line.amountFen)
        }
        if paired
            || planner.evidence.contains(where: {
                !$0.undone && $0.state != "ignored" && line.resemblesReceipt($0.line)
            })
            || planner.entries.contains(where: {
                !$0.isReversed && $0.amountFen == line.amountFen
                    && line.nearReceipt($0.occurredAt, merchant: $0.memo)
            })
        {
            return .candidate
        }
        if limits != nil && reimport { return .imageCheck }
        if line.externalID == nil { return .missingID }
        if line.dateOnly { return .uncertainDate }
        // A remote model is never sufficient proof of a charge. Refunds,
        // transfers, repayments and unclear status already carry review reasons.
        if !draft.verified { return .imageCheck }
        return nil
    }
}

extension LedgerStore {
    func commitReceipts(_ shown: ReceiptPlan, permit: RulePermit) async throws {
        try await queue.write { db in
            let grant = try permit.claimImport(on: queue)
            guard grant.scope == shown.batch.scope, shown.batch.valid else { throw ImportError.stale }
            let verified = try shown.batch.plan(in: db, now: grant.now)
            guard verified.equivalent(to: shown), verified.importCount > 0 else { throw ImportError.stale }
            let images = Dictionary(uniqueKeysWithValues: shown.batch.rows.map { ($0.id, $0.fingerprint) })
            var deadline: Int64?
            for group in verified.groups where group.importCount > 0 {
                try Task.checkCancellation()
                let rules = try Self.writeImport(
                    db, preview: group, requestID: UUID(), grant: group.automaticCount == 0 ? nil : grant)
                if let end = rules.expires { deadline = min(end, deadline ?? end) }
                let batch = rules.batch
                try batch.log(
                    db, entity: "import_batches", key: batch.id, field: "image_import",
                    new: shown.batch.limits == nil ? "reviewed" : "authorized")
                if let limits = shown.batch.limits {
                    try batch.log(
                        db, entity: "import_batches", key: batch.id, field: "image_limits",
                        new: "\(shown.id.uuidString)|\(limits.singleFen)|\(limits.totalFen)")
                }
                for item in group.items where item.decision != .duplicate && item.decision != .excluded {
                    try batch.log(
                        db, entity: "source_events", key: item.line.id, field: "receipt_digest", new: images[item.id])
                }
            }
            guard shown.batch.valid else { throw ImportError.stale }
            try permit.finish(started: grant.now, expires: deadline)
        }
    }
}
