import Foundation
import GRDB

/// The preview is read-only. Project earlier providers into the next planner
/// so its candidates and credit balance are the same as during the final write.
private struct ReconciliationProjection {
    var entries = [LedgerEntry]()
    var evidence = [ImportEvidence]()
    var remainingCredit = [String: Int64]()
    var settledFunds = Set<String>()
    var postingIDs = [Int: UUID]()
    var targets = [String: ReconciliationTarget]()

    func planner(addingTo base: ImportPlanner) -> ImportPlanner {
        let accounts = base.accounts.map { account in
            ImportAccount(
                id: account.id, name: account.name, kind: account.kind, openingDay: account.openingDay,
                availableCredit: remainingCredit[account.id] ?? account.availableCredit,
                openingThrough: account.openingThrough)
        }
        return ImportPlanner(
            document: base.document, accounts: accounts, entries: base.entries + entries, bills: base.bills,
            evidence: base.evidence + evidence, ruleSources: base.ruleSources, imageBatches: base.imageBatches,
            funds: base.funds.filter { !settledFunds.contains($0.id) })
    }

    mutating func append(_ group: ImportPreview, planner: ImportPlanner) throws {
        let accounts = Dictionary(uniqueKeysWithValues: planner.accounts.map { ($0.id, $0) })
        let byID = Dictionary(uniqueKeysWithValues: planner.entries.map { ($0.id, $0) })
        let sources = Dictionary(grouping: planner.evidence.filter { !$0.undone && $0.transactionID != nil }) {
            $0.transactionID ?? ""
        }
        let source = group.document.source
        let batch = group.id.uuidString
        for item in group.items {
            try Task.checkCancellation()
            let line = item.line
            if let settlement = item.settlement { settledFunds.insert(settlement.itemID) }
            if let id = item.accountID, let left = remainingCredit[id] ?? accounts[id]?.availableCredit {
                remainingCredit[id] = try item.applyingCreditChange(to: left)
            }
            let transaction: String?
            let reason: ImportReason?
            switch item.decision {
            case .duplicate, .excluded: continue
            case .review(let issue):
                reason = issue
                transaction = nil
            case .match(let id):
                guard let entry = byID[id] else { throw ImportError.stale }
                reason = nil
                transaction = id
                if targets[id] == nil {
                    targets[id] = ReconciliationTarget(
                        source: sources[id]?.first?.source, merchant: entry.memo ?? entry.accountName,
                        date: entry.occurredAt, projected: false)
                }
            case .post:
                guard let account = accounts[item.accountID ?? ""],
                    let kind = line.kind.ordinary ?? item.settlement?.kind.entryKind
                else {
                    throw ImportError.invalidChoice
                }
                let request = UUID()
                postingIDs[item.id] = request
                let id = request.uuidString
                transaction = id
                reason = nil
                let draft = EntryDraft(
                    kind: kind, amountFen: line.amountFen, accountID: account.id, channel: source.name,
                    memo: line.merchant, category: item.category)
                entries.append(
                    LedgerEntry(
                        id: id, draft: draft, accountName: account.name, destinationName: nil, occurredAt: line.date,
                        businessDay: line.day, reversedAt: nil, statementID: nil, linkedBill: nil,
                        originalExpenseID: item.settlement?.expenseID,
                        refundedFen: 0, historical: item.historical, settlesFund: item.settlement != nil))
                targets[id] = ReconciliationTarget(
                    source: source, merchant: line.merchant, date: line.date, projected: true)
            }
            evidence.append(
                ImportEvidence(
                    batchID: batch, source: source, scope: group.document.scope, line: line, accountID: item.accountID,
                    reason: reason, conflictsWith: item.conflictsWith, acceptedVersionFen: nil, linkID: nil,
                    transactionID: transaction, createdEntry: item.decision == .post,
                    hasActiveEntry: item.decision == .post, state: reason == nil ? "accepted" : "pending", undone: false
                ))
        }
    }
}

extension ReconciliationInput {
    func preview(_ db: Database, now: Int64) throws -> ReconciliationPlan {
        var projection = ReconciliationProjection()
        var groups = [ImportPreview]()
        let registry = try RuleRegistry(db, now: now)
        for document in statements {
            try Task.checkCancellation()
            let base = try ImportQueries.planner(db, document: document)
            let planner = projection.planner(addingTo: base)
            var options = options(for: document)
            let initial = try planner.preview(options: options)
            // The same order in two overlapping exports can have conflicting
            // manual account selections. Never silently choose the first one.
            var choices = [String: String]()
            var ambiguous = Set<String>()
            for item in initial.items {
                let account = item.accountID ?? ""
                if let earlier = choices.updateValue(account, forKey: item.line.id), earlier != account {
                    ambiguous.insert(item.line.id)
                }
            }
            for item in initial.items where ambiguous.contains(item.line.id) {
                options.reviewReasons[item.id] = .missingAccount
                options.rowAccounts[item.id] = ""
            }
            var group = ambiguous.isEmpty ? initial : try planner.preview(options: options)
            group.ruleNotices = try registry.notices(for: group, binding: scope.binding, in: db)
            if group.automaticCount > 0 { group.ruleScope = scope }
            try projection.append(group, planner: planner)
            groups.append(group)
        }
        _ = try groups.reduce(Int64(0)) { try sumFen($0, $1.expenseFen) }
        _ = try groups.reduce(Int64(0)) { try sumFen($0, $1.incomeFen) }
        return ReconciliationPlan(
            input: self, groups: groups, targets: projection.targets, postingIDs: projection.postingIDs)
    }
}

extension LedgerStore {
    func commitReconciliation(_ plan: ReconciliationPlan, permit: RulePermit) async throws {
        try await queue.write { db in
            let grant = try permit.claimImport(on: queue)
            guard grant.scope == plan.input.scope, plan.importCount > 0, .now < plan.expires
            else { throw ImportError.stale }
            var deadline: Int64?
            for group in plan.groups {
                try Task.checkCancellation()
                guard group.importCount > 0 else {
                    // An unchanged group may be all duplicates. If a prior import
                    // has been undone since preview, the plan is no longer valid.
                    let fresh = try ImportQueries.preview(db, document: group.document, options: group.options)
                    guard fresh.items == group.items else { throw ImportError.stale }
                    continue
                }
                // writeImport repeats the planner with real earlier postings.
                // Any changed match, quota or balance rolls back every provider.
                let result = try Self.writeImport(
                    db, preview: group, requestID: group.id, grant: group.automaticCount > 0 ? grant : nil,
                    postingTime: grant.now, postingIDs: plan.postingIDs)
                if let expiry = result.expires { deadline = min(deadline ?? expiry, expiry) }
                let batch = result.batch
                try batch.log(
                    db, entity: "import_batches", key: batch.id, field: "reconciliation", new: plan.id.uuidString)
                for item in group.items where group.ruleNotices[item.id]?.applies == true {
                    try batch.log(
                        db, entity: "source_events", key: item.line.id, field: "reconciled_category", new: item.line.id)
                }
            }
            guard .now < plan.expires else { throw ImportError.stale }
            try permit.finish(started: grant.now, expires: deadline)
        }
    }
}
