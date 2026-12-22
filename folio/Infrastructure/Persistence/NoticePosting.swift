import Foundation
import GRDB

extension PostingPolicy {
    /// Receipt never opens the database. Capture the policy only if it could
    /// already authorize this source. A name supplied by Shortcuts is not proof.
    func noticeVersion(for notice: PaymentNotice, clock: RuleClock.Reading) -> UUID? {
        guard clock.reliable, clock.seconds >= changed, notice.event == .expense,
            notice.externalID != nil, notice.occurredAt != nil, notice.merchant != nil,
            rules.contains(where: {
                $0.draft.acceptsNotices && $0.active(at: clock.seconds)
                    && (notice.source == .bank || $0.draft.provider == notice.source)
            })
        else { return nil }
        return version
    }
}

/// Built only from an unambiguous one-to-one pair in the current ledger
/// snapshot. One wallet observation owns the entry. Bank proof shares its undo.
private struct NoticePair {
    typealias Item = PaymentNoticeJournal.Item
    let wallet: Item
    let bank: Item
    let account: ImportAccount
    let document: StatementDocument
    let receipt: NoticeReceipt

    init?(_ candidate: PaymentNoticePreview.Candidate, in journal: PaymentNoticeJournal, accounts: [ImportAccount]) {
        guard candidate.decision == .review(.manual), candidate.notices.count == 2,
            let wallet = journal.items.first(where: { $0.notice == candidate.notices[0] }),
            let bank = journal.items.first(where: { $0.notice == candidate.notices[1] }),
            let account = accounts.first(where: { $0.id == candidate.accountID }),
            let shop = wallet.notice.merchant, let time = wallet.notice.occurredAt,
            let order = wallet.notice.externalID, let bankTime = bank.notice.occurredAt,
            let bankOrder = bank.notice.externalID,
            case .card(let issuer, let tail, _) = wallet.notice.funding,
            account.kind == .bank || account.kind == .creditCard
        else { return nil }
        self.wallet = wallet
        self.bank = bank
        self.account = account
        receipt = NoticeReceipt(bankOrder: bankOrder, bankSeconds: Int64(bankTime.timeIntervalSince1970))
        let notice = wallet.notice
        let scope = NoticeReceipt.scope
        let id = StatementValues.digest([scope, notice.source.rawValue, order, bankOrder])
        // An account nickname is mutable and can omit both issuer and card type.
        let method = issuer + (account.kind == .creditCard ? "信用卡" : "储蓄卡") + "(\(tail))"
        let line = StatementLine(
            id: id, row: 1, kind: .payment, direction: .outgoing, amountFen: notice.amountFen,
            date: time, dateOnly: false, merchant: shop, method: method, category: notice.category,
            externalID: order, reason: nil, identifiedMerchant: true)
        document = StatementDocument(source: notice.source, scope: scope, lines: [line], skipped: [])
    }

    var received: Int64 { Int64(max(wallet.notice.receivedAt, bank.notice.receivedAt).timeIntervalSince1970) }

    func proposal(in db: Database) throws -> ImportPreview? {
        let planner = try ImportQueries.planner(db, document: document)
        // Include ignored and undone evidence on both sides. A retry after
        // SQLite committed but before queue cleanup cannot revive a charge.
        guard
            !planner.evidence.contains(where: { item in
                item.paymentOrder(from: wallet.notice.source) == wallet.notice.externalID
                    || item.paymentOrder(from: .bank) == bank.notice.externalID
            })
        else { return nil }
        return try planner.preview(options: ImportOptions(rowAccounts: [1: account.id]))
    }

    func log(_ db: Database, batch: LedgerCommand, confirmed: Bool) throws {
        guard let key = document.lines.first?.id else { throw ImportError.stale }
        try batch.log(
            db, entity: "source_events", key: key, field: "notice_pair",
            old: receipt.bankOrder, new: String(receipt.bankSeconds))
        if confirmed {
            try batch.log(db, entity: "source_events", key: key, field: "notice_confirmation", new: "manual")
        }
    }

    func eligibility(_ rule: StandingRule, in journal: PaymentNoticeJournal, version: UUID, now: Int64) -> ImportReason?
    {
        guard wallet.policy == version, bank.policy == version, rule.draft.acceptsNotices,
            rule.active(at: now), rule.accountName == account.name,
            PostingDraft.supportsNotices(provider: wallet.notice.source, account: account.kind)
        else { return .postingScope }
        guard let walletGrant = journal.grants[wallet.origin], let bankGrant = journal.grants[bank.origin] else {
            return .postingScope
        }
        let after = max(rule.granted, Int64(max(walletGrant, bankGrant).timeIntervalSince1970))
        for item in [wallet, bank] {
            guard let occurred = item.notice.occurredAt, Int64(occurred.timeIntervalSince1970) > after,
                occurred <= item.notice.receivedAt, received <= now,
                now - Int64(item.notice.receivedAt.timeIntervalSince1970) <= 86400
            else { return .postingDate }
        }
        return nil
    }
}

private struct NoticePosting: Sendable {
    let workspace: AgentWorkspace
    let journal: PaymentNoticeJournal
    let policy: PostingPolicy

    /// A review-only pass must not publish a new revision and start itself again.
    struct ReviewOnly: Error { let reasons: [UUID: ImportReason] }

    private func recheck() throws {
        guard try PaymentNoticeJournal.snapshot(in: workspace) == journal,
            try PostingPolicy.read(in: workspace) == policy
        else { throw ImportError.stale }
    }

    /// A single explicit confirmation can accept a new shop or an amount
    /// outside the standing allowance. It cannot override conflicting evidence.
    func confirm(_ ids: Set<UUID>, in db: Database, permit: RulePermit, queue: DatabaseQueue) throws {
        let grant = try permit.claimImport(on: queue)
        try recheck()
        guard grant.scope.binding == workspace.binding, ids.count == 2 else { throw ImportError.stale }
        let snapshot = try LedgerStore.snapshot(db, on: Date(timeIntervalSince1970: TimeInterval(grant.now)))
        let plan = try snapshot.previewPaymentNotices(journal.items.map(\.notice))
        let accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
        for candidate in plan.candidates where candidate.verifiedPair {
            guard let pair = NoticePair(candidate, in: journal, accounts: accounts),
                ids == [pair.wallet.id, pair.bank.id]
            else { continue }
            guard let preview = try pair.proposal(in: db), preview.newCount == 1, pair.received <= grant.now else {
                throw ImportError.invalidChoice
            }
            let written = try LedgerStore.writeImport(
                db, preview: preview, requestID: UUID(), grant: nil, postingTime: grant.now)
            try pair.log(db, batch: written.batch, confirmed: true)
            try recheck()
            try permit.finish(started: grant.now)
            return
        }
        throw ImportError.stale
    }

    func commit(_ db: Database, permit: RulePermit, queue: DatabaseQueue) throws -> [UUID: ImportReason] {
        let grant = try permit.claimImport(on: queue)
        try recheck()
        guard grant.scope.binding == workspace.binding, grant.now >= policy.changed else { throw ImportError.stale }
        let snapshot = try LedgerStore.snapshot(db, on: Date(timeIntervalSince1970: TimeInterval(grant.now)))
        let plan = try snapshot.previewPaymentNotices(journal.items.map(\.notice))
        let accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
        var usage = try PostingHistory(db, now: grant.now)
        guard grant.now >= usage.lastPosting else { throw ImportError.stale }
        var expiry = PostingUsage.startOfDay(grant.now) + 86400
        var outcomes: [UUID: ImportReason] = [:]
        var posted = false
        for candidate in plan.candidates {
            try Task.checkCancellation()
            // SQLite may have committed before the device queue was saved.
            // Retire only the pending local IDs confirmed by this snapshot.
            if case .recorded = candidate.decision {
                for item in journal.items where item.policy != nil && candidate.notices.contains(item.notice) {
                    outcomes[item.id] = .manual
                }
                continue
            }
            guard let pair = NoticePair(candidate, in: journal, accounts: accounts),
                pair.wallet.policy != nil || pair.bank.policy != nil
            else { continue }
            func finish(_ reason: ImportReason) {
                outcomes[pair.wallet.id] = reason
                outcomes[pair.bank.id] = reason
            }
            guard candidate.verifiedPair else {
                finish(.noticePartner)
                continue
            }
            let rules = policy.rules.filter {
                let draft = $0.draft
                return $0.enabled && draft.acceptsNotices && draft.provider == pair.wallet.notice.source
                    && draft.accountID == pair.account.id
                    && (draft.merchant == nil || draft.merchant == pair.wallet.notice.merchant)
            }
            guard rules.count == 1, let rule = rules.first else {
                finish(.postingScope)
                continue
            }
            if let reason = pair.eligibility(rule, in: journal, version: policy.version, now: grant.now) {
                finish(reason)
                continue
            }
            guard let initial = try pair.proposal(in: db) else {
                finish(.candidate)
                continue
            }
            let standing = try StandingPlan(
                db, preview: initial, rules: rules, received: pair.received, grant: grant, usage: &usage)
            let preview = standing.preview
            guard preview.newCount == 1 else {
                if case .review(let reason) = preview.items.first?.decision {
                    finish(reason)
                } else {
                    finish(.candidate)
                }
                continue
            }
            let result = try LedgerStore.writeImport(
                db, preview: preview, requestID: UUID(), grant: preview.automaticCount == 0 ? nil : grant,
                postingTime: grant.now)
            try standing.audit(db, batch: result.batch, fingerprints: [:], received: pair.received)
            try pair.log(db, batch: result.batch, confirmed: false)
            expiry = min(expiry, rule.expires ?? .max, result.expires ?? .max)
            finish(.manual)
            posted = true
        }
        try recheck()
        try permit.finish(started: grant.now, expires: expiry)
        guard posted else { throw ReviewOnly(reasons: outcomes) }
        return outcomes
    }
}

extension LedgerSession {
    func confirmPaymentNotices(_ ids: Set<UUID>, scope: RuleScope) async throws {
        guard acceptsShares, let workspace = try noticeWorkspace(), workspace.binding == scope.binding else {
            throw ImportError.stale
        }
        let posting = NoticePosting(
            workspace: workspace, journal: try PaymentNoticeJournal.read(in: workspace),
            policy: try PostingPolicy.read(in: workspace))
        try await withRulePermission(scope) { store, permit in
            postingPermit = permit
            defer { if postingPermit === permit { postingPermit = nil } }
            try await store.queue.write { db in
                try posting.confirm(ids, in: db, permit: permit, queue: store.queue)
            }
        }
    }

    func processPaymentNotices() async throws {
        let scope = try currentRuleScope()
        guard acceptsShares, let workspace = try noticeWorkspace(), workspace.binding == scope.binding else {
            throw ImportError.stale
        }
        let journal = try PaymentNoticeJournal.read(in: workspace)
        guard journal.items.contains(where: { $0.policy != nil && $0.notice.source == .bank }),
            journal.items.contains(where: { $0.policy != nil && $0.notice.source != .bank })
        else { return }
        let posting = NoticePosting(
            workspace: workspace, journal: journal, policy: try PostingPolicy.read(in: workspace))
        var outcomes = [UUID: ImportReason]()
        do {
            try await withRulePermission(scope) { store, permit in
                postingPermit = permit
                defer { if postingPermit === permit { postingPermit = nil } }
                outcomes = try await store.queue.write { db in
                    try posting.commit(db, permit: permit, queue: store.queue)
                }
            }
        } catch let review as NoticePosting.ReviewOnly {
            outcomes = review.reasons
        }
        guard !outcomes.isEmpty, try noticeWorkspace()?.binding == workspace.binding else { return }
        // Preserve new deliveries and revocations that arrived while committing.
        var current = try PaymentNoticeJournal.read(in: workspace)
        current.finish(outcomes)
        try current.persist(in: workspace)
        refreshPaymentInbox()
    }
}
