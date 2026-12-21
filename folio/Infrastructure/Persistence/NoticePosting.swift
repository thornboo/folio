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
            let bankOrder = bank.notice.externalID
        else { return nil }
        self.wallet = wallet
        self.bank = bank
        self.account = account
        receipt = NoticeReceipt(bankOrder: bankOrder, bankSeconds: Int64(bankTime.timeIntervalSince1970))
        let notice = wallet.notice
        let scope = NoticeReceipt.scope
        let id = StatementValues.digest([scope, notice.source.rawValue, order, bankOrder])
        let line = StatementLine(
            id: id, row: 1, kind: .payment, direction: .outgoing, amountFen: notice.amountFen,
            date: time, dateOnly: false, merchant: shop, method: account.name, category: notice.category,
            externalID: order, reason: nil, identifiedMerchant: true)
        document = StatementDocument(source: notice.source, scope: scope, lines: [line], skipped: [])
    }

    var received: Int64 { Int64(max(wallet.notice.receivedAt, bank.notice.receivedAt).timeIntervalSince1970) }

    func eligibility(_ rule: StandingRule, in journal: PaymentNoticeJournal, version: UUID, now: Int64) -> ImportReason?
    {
        guard wallet.policy == version, bank.policy == version, rule.draft.acceptsNotices,
            rule.active(at: now), rule.accountName == account.name,
            PostingDraft.supportsNotices(provider: wallet.notice.source, account: account.kind)
        else { return .postingScope }
        guard bank.notice.channel == wallet.notice.source, bank.notice.externalID != wallet.notice.externalID,
            let name = wallet.notice.merchant, RuleSource.identified(name, provider: wallet.notice.source)
        else { return .noticePartner }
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
            guard let pair = NoticePair(candidate, in: journal, accounts: accounts),
                pair.wallet.policy != nil || pair.bank.policy != nil
            else { continue }
            func finish(_ reason: ImportReason) {
                outcomes[pair.wallet.id] = reason
                outcomes[pair.bank.id] = reason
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
            let planner = try ImportQueries.planner(db, document: pair.document)
            // Include ignored and undone evidence on both sides. A retry after
            // SQLite committed but before queue cleanup cannot revive a charge.
            if planner.evidence.contains(where: { item in
                item.paymentOrder(from: pair.wallet.notice.source) == pair.wallet.notice.externalID
                    || item.paymentOrder(from: .bank) == pair.bank.notice.externalID
            }) {
                finish(.candidate)
                continue
            }
            let initial = try planner.preview(options: ImportOptions(rowAccounts: [1: pair.account.id]))
            let standing = try StandingPlan(
                db, preview: initial, rules: rules, received: pair.received, grant: grant, usage: &usage)
            let preview = standing.preview
            guard preview.newCount == 1, let item = preview.items.first else {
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
            try result.batch.log(
                db, entity: "source_events", key: item.line.id, field: "notice_pair",
                old: pair.receipt.bankOrder, new: String(pair.receipt.bankSeconds))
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
