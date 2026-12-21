import Foundation
import Observation
import UIKit

/// Only a visible ledger gets a preview. No background task opens the database
/// to answer a caller or reuses a screenshot, file or mail posting rule.
@MainActor @Observable
final class PaymentNoticeInbox {
    struct Row: Identifiable, Sendable {
        let id: UUID
        let ids: Set<UUID>
        let origins: [PaymentNoticeOrigin]
        let payment: PaymentNotice
        let account: String?
        let decision: PaymentNoticePreview.Decision
        let canConfirm: Bool
        let noticeBatchID: String?
        let automatic: Bool
        let settledBy: [StatementSource]
        let hasPendingOrder: Bool

        var awaitingStatement: Bool { noticeBatchID != nil && settledBy.isEmpty }
        var reversed: Bool { decision == .review(.noticeReversed) }
        var inStatementReview: Bool { hasPendingOrder && !recorded && !reversed }
        var needsReview: Bool { !recorded && !reversed && !inStatementReview }

        var recorded: Bool {
            if case .recorded = decision { return true }
            return false
        }
    }

    private(set) var sources = Set<PaymentNoticeOrigin>()
    private(set) var rows = [Row]()
    private(set) var pending = 0
    private(set) var overflow = false
    private(set) var failed = false
    private(set) var matching = false
    private(set) var hasPostingPair = false
    var postingFailed = false
    @ObservationIgnored private var task: Task<Void, Never>?

    var hasContent: Bool { matching || !rows.isEmpty || requiresAttention }

    var requiresAttention: Bool { overflow || failed || postingFailed }

    func clear(failed: Bool = false) {
        task?.cancel()
        task = nil
        sources = []
        rows = []
        pending = 0
        overflow = false
        matching = false
        hasPostingPair = false
        postingFailed = false
        self.failed = failed
    }

    func display(_ journal: PaymentNoticeJournal, snapshot: LedgerSnapshot) {
        clear()
        sources = journal.sources
        overflow = !journal.overflow.isEmpty
        guard !journal.items.isEmpty else { return }
        let eligible = journal.items.filter { $0.policy != nil && $0.notice.event == .expense }
        hasPostingPair =
            eligible.contains { $0.notice.source == .bank } && eligible.contains { $0.notice.source != .bank }
        matching = true
        task = Task { [weak self] in
            do {
                let result = try await Self.preview(journal.items, snapshot: snapshot)
                try Task.checkCancellation()
                self?.rows = result
                self?.pending = result.count(where: \.needsReview)
                self?.matching = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed = true
                self?.matching = false
            }
        }
    }

    @concurrent
    static func preview(_ items: [PaymentNoticeJournal.Item], snapshot: LedgerSnapshot) async throws -> [Row] {
        let accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
        let plan = try snapshot.previewPaymentNotices(items.map(\.notice))
        let pendingOrders = Set(snapshot.imports.pending.compactMap(PendingOrder.init))
        // Unnumbered notices may have identical values. Consume each local ID
        // exactly once, so removing one candidate cannot also discard its twin.
        var remaining = items
        let rows = try plan.candidates.map { candidate -> Row in
            let group = try candidate.notices.map { notice in
                guard let index = remaining.firstIndex(where: { $0.notice == notice }) else { throw ImportError.stale }
                return remaining.remove(at: index)
            }
            guard let primary = group.first else { throw ImportError.stale }
            // Both the wallet and bank reference can point to a pending file
            // row. Retain the notification for inspection, with one inbox task.
            let covered = candidate.notices.compactMap(PendingOrder.init).contains(where: pendingOrders.contains)
            var decision = candidate.decision
            if decision == .review(.manual), primary.notice.event == .expense {
                if let reason = group.compactMap(\.review).first {
                    decision = .review(reason)
                } else if group.count == 1 {
                    decision = .review(.noticePartner)
                }
            }
            var owner: ImportEvidence?
            var settledBy = [StatementSource]()
            if case .recorded(let transaction) = decision {
                let links = snapshot.imports.linked[transaction] ?? []
                owner = links.first { $0.notice != nil && $0.createdEntry }
                if owner != nil {
                    settledBy = StatementSource.allCases.filter { provider in
                        links.contains { $0.settlesNotice && $0.source == provider }
                    }
                }
            }
            let canConfirm: Bool
            switch decision {
            case .review(.manual), .review(.postingMerchant), .review(.postingSingle), .review(.postingDaily),
                .review(.postingMonthly), .review(.postingDate), .review(.postingScope):
                canConfirm = candidate.verifiedPair
            default: canConfirm = false
            }
            return Row(
                id: primary.id, ids: Set(group.map(\.id)), origins: group.map(\.origin), payment: primary.notice,
                account: accounts.first { $0.id == candidate.accountID }?.name, decision: decision,
                canConfirm: canConfirm && !covered, noticeBatchID: owner?.batchID,
                automatic: owner?.notice?.confirmed == false,
                settledBy: settledBy, hasPendingOrder: covered)
        }
        return rows.sorted { $0.payment.receivedAt > $1.payment.receivedAt }
    }
}

/// Only a reliable reference and the same source, flow and amount can
/// suppress an extra task. Never merge by amount and time alone.
private struct PendingOrder: Hashable {
    let source: StatementSource
    let order: String
    let kind: EvidenceKind
    let amount: Int64

    init?(_ event: ImportEvidence) {
        guard event.scope == FamiliarMerchants.defaultScope, let key = event.line.externalID else { return nil }
        source = event.source
        order = key
        kind = event.line.kind
        amount = event.line.amountFen
    }

    init?(_ notice: PaymentNotice) {
        guard let key = notice.externalID, notice.event != .unknown else { return nil }
        source = notice.source
        order = key
        kind = notice.event.kind(in: notice.source)
        amount = notice.amountFen
    }
}

extension LedgerSession {
    /// Fetch the marker and grant again for every delivery. Parsing, duplicate
    /// checks and the protected write form one non-suspending main-actor turn.
    @discardableResult
    func receivePaymentNotice(
        from source: PaymentNoticeOrigin, app: String, title: String, subtitle: String = "",
        body: String, deliveredAt: Date
    ) throws -> Bool {
        try Task.checkCancellation()
        guard PaymentNoticeOrigin.resolve(app: app) == source, let workspace = try noticeWorkspace() else {
            return false
        }
        let now = Date.now
        var journal = try PaymentNoticeJournal.read(in: workspace, now: now)
        guard journal.allows(source, deliveredAt: deliveredAt, now: now),
            let notice = PaymentNoticeReader.read(
                app: app, title: title, subtitle: subtitle, body: body, receivedAt: deliveredAt)
        else { return false }
        let previousOverflow = journal.overflow
        let policy = try? PostingPolicy.read(in: workspace)
        let version = policy.flatMap { $0.noticeVersion(for: notice, clock: ruleClock.read()) }
        let received = journal.append(notice, from: source, now: now, policy: version)
        guard received || journal.overflow != previousOverflow else { return false }
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        try journal.persist(in: workspace)
        if case .ready(let snapshot) = state, UIApplication.shared.applicationState == .active {
            paymentInbox.display(journal, snapshot: snapshot)
            if paymentInbox.hasPostingPair { inbox.refresh() }
        }
        return received
    }

    func refreshPaymentInbox() {
        guard acceptsShares, case .ready(let snapshot) = state, !preferences.bool(forKey: "maskAmounts"),
            UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState == .active
        else {
            paymentInbox.clear()
            return
        }
        do {
            guard let workspace = try noticeWorkspace() else { throw ImportError.stale }
            paymentInbox.display(try PaymentNoticeJournal.read(in: workspace), snapshot: snapshot)
        } catch {
            paymentInbox.clear(failed: true)
        }
    }

    func setNoticeSource(_ source: PaymentNoticeOrigin, enabled: Bool, binding: UUID) throws {
        if !enabled { postingPermit?.invalidate() }
        try editNotices(binding: binding, stopping: !enabled) {
            $0.set(source, enabled: enabled, now: .now)
        }
    }

    func removePaymentNotices(_ ids: Set<UUID>, binding: UUID) throws {
        try editNotices(binding: binding) { journal in
            guard !ids.isEmpty, ids.isSubset(of: Set(journal.items.map(\.id))) else { throw ImportError.stale }
            journal.remove(ids)
        }
    }

    func acknowledgeMissedNotices(binding: UUID) throws {
        try editNotices(binding: binding) { $0.acknowledgeOverflow() }
    }

    func resetPaymentNotices(binding: UUID) throws {
        try editNotices(binding: binding, reset: true) { _ in }
    }

    private func editNotices(
        binding: UUID, stopping: Bool = false, reset: Bool = false,
        _ change: (inout PaymentNoticeJournal) throws -> Void
    ) throws {
        guard acceptsShares, UIApplication.shared.applicationState == .active,
            case .ready(let snapshot) = state, stopping || !saving, let workspace = try noticeWorkspace(),
            workspace.binding == binding
        else { throw ImportError.stale }
        var journal = reset ? PaymentNoticeJournal(binding: binding) : try PaymentNoticeJournal.read(in: workspace)
        try change(&journal)
        try journal.persist(in: workspace)
        paymentInbox.display(journal, snapshot: snapshot)
    }
}
