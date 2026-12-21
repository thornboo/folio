import Foundation
import GRDB

/// Only the inbox supplies these inputs. The share extension has no database
/// access, and there is no model/tool path for constructing this permission.
enum StandingDelivery: Sendable {
    /// A pure replay needs file cleanup but must not republish a new ledger
    /// revision or invalidate another review already on screen.
    struct Replay: Error { let files: [ShareFile] }

    case statement(ShareFile, StatementDocument)
    case pictures([ShareFile], [ReceiptDraft])

    private var photos: Bool {
        if case .pictures = self { return true }
        return false
    }

    private var files: [ShareFile] {
        switch self {
        case .statement(let file, _): [file]
        case .pictures(let files, _): files
        }
    }

    /// Reuse the one-off importer's conservative handling of orders, credit,
    /// local OCR proof and duplicates. The second pass can only narrow it.
    private func proposals(
        _ db: Database, grant: RulePermit.ImportGrant, accounts: Set<String>
    ) throws -> [ImportPreview] {
        let limits = ReceiptLimits(accounts: accounts, singleFen: .max, totalFen: .max)
        switch self {
        case .statement(let file, let document):
            guard file.kind != .image, file.kind != .zip, document.scope == FamiliarMerchants.defaultScope,
                !document.requiresManualReview
            else { throw ImportError.invalidChoice }
            return [try document.inboxPreview(db, limits: limits, scope: grant.scope, now: grant.now)]
        case .pictures(let files, let rows):
            guard files.allSatisfy({ $0.kind == .image }),
                Set(rows.map(\.fingerprint)).count == rows.count,
                Set(rows.map(\.fingerprint)).isSubset(of: Set(files.map(\.digest))),
                rows.allSatisfy({ $0.inspected && $0.evidence.localReading == $0.reading })
            else { throw ImportError.invalidChoice }
            let batch = ReceiptBatch(
                scope: grant.scope, accountScope: FamiliarMerchants.defaultScope, rows: rows, limits: limits,
                expires: .now.advanced(by: .seconds(300)))
            return try batch.plan(in: db, now: grant.now).groups
        }
    }

    func commit(
        _ db: Database, permit: RulePermit, queue: DatabaseQueue, expected: PostingPolicy, workspace: AgentWorkspace
    ) throws -> [ShareFile] {
        let grant = try permit.claimImport(on: queue)
        let policy = try PostingPolicy.read(in: workspace)
        guard let first = files.first, policy.permits(first.origin),
            files.allSatisfy({ $0.batch == first.batch && $0.received == first.received && $0.origin == first.origin }),
            grant.scope.binding == workspace.binding, policy == expected, grant.now >= policy.changed
        else { throw ImportError.stale }
        let received = Int64(first.received.timeIntervalSince1970)
        let accounts = try ImportAccount.choices(LedgerStore.cashAccounts(db), CreditQueries.accounts(db))
        let rules = policy.rules.filter { rule in
            rule.accepts(received: received, photos: photos, now: grant.now)
                && accounts.contains { $0.id == rule.draft.accountID && $0.name == rule.accountName }
        }
        guard !rules.isEmpty else { throw ImportError.noChanges }

        let proposals = try proposals(db, grant: grant, accounts: Set(rules.map(\.draft.accountID)))
        var usage = try PostingHistory(db, now: grant.now)
        guard grant.now >= usage.lastPosting else { throw ImportError.stale }
        // A long-running import cannot borrow quota from a different Beijing day.
        var expiry = PostingUsage.startOfDay(grant.now) + 86400
        var handled = Set<String>()
        var changed = false
        if case .pictures(_, let rows) = self {
            // Active fingerprints can be filtered before any preview group is made.
            // Retire those copies too, but never touch photos outside the grant.
            for row in rows where rules.contains(where: { $0.draft.provider == row.reading.source }) {
                handled.insert(row.fingerprint)
            }
        }
        for preview in proposals {
            try Task.checkCancellation()
            let applicable = rules.filter { $0.draft.provider == preview.document.source }
            guard !applicable.isEmpty else { continue }
            let fingerprints: [Int: String]
            switch self {
            case .statement(let file, _):
                fingerprints = [:]
                handled.insert(file.digest)
            case .pictures(_, let rows):
                fingerprints = Dictionary(
                    uniqueKeysWithValues: rows.filter { $0.reading.source == preview.document.source }
                        .map { ($0.id, $0.fingerprint) })
            }
            guard preview.importCount > 0 else { continue }
            if let end = applicable.compactMap(\.expires).min() { expiry = min(expiry, end) }
            let plan = try StandingPlan(
                db, preview: preview, rules: applicable, received: received, grant: grant, usage: &usage)
            let written = try LedgerStore.writeImport(
                db, preview: plan.preview, requestID: UUID(),
                grant: plan.preview.automaticCount == 0 ? nil : grant, postingTime: grant.now)
            if let end = written.expires { expiry = min(expiry, end) }
            try plan.audit(db, batch: written.batch, fingerprints: fingerprints, received: received)
            changed = true
        }
        guard !handled.isEmpty else { throw ImportError.noChanges }
        guard try PostingPolicy.read(in: workspace) == policy else { throw ImportError.stale }
        try permit.finish(started: grant.now, expires: expiry)
        let completed = files.filter { handled.contains($0.digest) }
        guard changed else { throw Replay(files: completed) }
        return completed
    }
}

struct StandingPlan {
    let preview: ImportPreview
    let applied: [Int: StandingRule]

    init(
        _ db: Database, preview: ImportPreview, rules: [StandingRule], received: Int64,
        grant: RulePermit.ImportGrant, usage: inout PostingHistory, authorizedAfter: Int64 = 0
    ) throws {
        let document = preview.document
        let planner = try ImportQueries.planner(db, document: document)
        let familiar = FamiliarMerchants(entries: planner.entries, evidence: planner.evidence)
        let prior = Set(
            planner.evidence.compactMap {
                $0.source == document.source && $0.line.kind != .refund ? $0.line.externalID : nil
            })
        var options = preview.options
        var allowed = [Int: StandingRule]()
        for item in preview.items {
            try Task.checkCancellation()
            switch item.decision {
            case .duplicate, .excluded: continue
            case .review(let reason):
                options.reviewReasons[item.id] = reason
                continue
            case .match:
                // Exact notification settlements only attach proof to a past
                // expense. They must still fall within this file grant.
                if !item.settlesNotice
                    || !rules.contains(where: {
                        $0.draft.accountID == item.accountID
                            && ($0.draft.merchant == nil || $0.draft.merchant == item.line.merchant)
                            && item.line.seconds > max($0.granted, authorizedAfter) && item.line.seconds <= received
                    })
                {
                    options.reviewReasons[item.id] = .candidate
                }
                continue
            case .post: break
            }
            let line = item.line
            guard !item.historical, line.kind.ordinary == .expense, line.direction == .outgoing, line.reason == nil,
                !line.dateOnly, line.amountFen > 0, let order = line.externalID,
                line.identifiedMerchant, RuleSource.identified(line.merchant, provider: document.source),
                let account = item.accountID
            else {
                options.reviewReasons[item.id] = .manual
                continue
            }
            let matching = rules.filter {
                $0.draft.accountID == account && ($0.draft.merchant == nil || $0.draft.merchant == line.merchant)
            }
            if prior.contains(order) {
                options.reviewReasons[item.id] = .candidate
            } else if matching.count != 1 || line.method == "未注明方式" {
                options.reviewReasons[item.id] = .postingScope
            } else if line.seconds <= max(matching[0].granted, authorizedAfter) || line.seconds > received {
                options.reviewReasons[item.id] = .postingDate
            } else if !familiar.shops(document.source, account).contains(line.merchant) {
                options.reviewReasons[item.id] = .postingMerchant
            } else if let reason = usage.reserve(line.amountFen, under: matching[0]) {
                options.reviewReasons[item.id] = reason
            } else {
                allowed[item.id] = matching[0]
            }
        }

        var final = try planner.preview(options: options)
        let posted = final.items.filter { $0.decision == .post }
        guard final.items.allSatisfy({ !$0.isMatch || $0.settlesNotice }), final.incomeFen == 0,
            posted.count == allowed.count,
            posted.allSatisfy({ allowed[$0.id]?.draft.accountID == $0.accountID && allowed[$0.id] != nil })
        else { throw ImportError.stale }
        // A classification grant is evaluated separately after filtering the
        // final posting set. No classification grant can authorize an expense.
        final.ruleNotices = try RuleRegistry(db, now: grant.now).notices(
            for: final, binding: grant.scope.binding, in: db)
        if final.automaticCount > 0 { final.ruleScope = grant.scope }
        self.preview = final
        applied = allowed
    }

    func audit(_ db: Database, batch: LedgerCommand, fingerprints: [Int: String], received: Int64) throws {
        try batch.log(db, entity: "import_batches", key: batch.id, field: "standing_import", new: String(received))
        if !fingerprints.isEmpty {
            try batch.log(db, entity: "import_batches", key: batch.id, field: "image_import", new: "standing")
        }
        var logged = Set<String>()
        for item in preview.items where item.decision != .duplicate && item.decision != .excluded {
            try Task.checkCancellation()
            let key = item.line.id
            if let digest = fingerprints[item.id] {
                try batch.log(db, entity: "source_events", key: key, field: "receipt_digest", new: digest)
            }
            if let rule = applied[item.id] {
                let version = rule.generation.uuidString
                try batch.log(
                    db, entity: "source_events", key: key, field: "standing_expense", old: version, new: rule.id)
                if logged.insert(rule.id).inserted {
                    let draft = rule.draft
                    try batch.log(
                        db, entity: "posting_rules", key: version, field: "limits",
                        new:
                            "\(rule.id)|\(rule.granted)|\(rule.expires ?? 0)|\(draft.singleFen)|\(draft.dailyFen)|\(draft.monthlyFen)"
                    )
                }
            } else if item.isMatch && item.settlesNotice {
                continue
            } else if case .review(let reason) = item.decision {
                try batch.log(db, entity: "source_events", key: key, field: "standing_review", new: reason.rawValue)
            } else {
                throw ImportError.stale
            }
        }
    }
}
