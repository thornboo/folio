import Foundation

/// The wallet owns one expense in a namespace no statement alias can produce.
/// Bank proof is part of that same operation. Neither proof consumes the real
/// statement's unique order ID, so either export can arrive first.
struct NoticeReceipt: Sendable {
    static let scope = "payment-notice-v1"
    let bankOrder: String
    let bankSeconds: Int64
    var confirmed = false
}

extension ImportEvidence {
    func paymentOrder(from provider: StatementSource) -> String? {
        guard line.kind != .refund else { return nil }
        if source == provider { return line.externalID }
        return provider == .bank ? notice?.bankOrder : nil
    }
}

/// A settlement only links evidence. The original posting, its classification
/// and the allowance consumed when it was created are left untouched.
struct NoticeReconciliation {
    private let byOrder: [String: [ImportEvidence]]
    private let entries: [String: LedgerEntry]
    private let links: [String: [ImportEvidence]]
    private let document: StatementDocument
    private let accounts: [ImportAccount]

    init(_ planner: ImportPlanner) {
        let document = planner.document
        self.document = document
        accounts = planner.accounts
        let owners = planner.evidence.filter {
            $0.scope == NoticeReceipt.scope && $0.paymentOrder(from: document.source) != nil
        }
        byOrder = Dictionary(grouping: owners) { $0.paymentOrder(from: document.source) ?? "" }
        entries = owners.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: planner.entries.map { ($0.id, $0) })
        links =
            owners.isEmpty
            ? [:]
            : Dictionary(
                grouping: planner.evidence.filter {
                    !$0.undone && $0.transactionID != nil
                }
            ) { $0.transactionID ?? "" }
    }

    /// Only this exact order can use its saved card proof. Never promote a
    /// guessed mapping to all the other rows in the file.
    func account(for line: StatementLine) -> ImportAccount? {
        guard document.scope == FamiliarMerchants.defaultScope, line.kind.ordinary == .expense,
            let order = line.externalID, let owners = byOrder[order], owners.count == 1,
            let owner = owners.first, !owner.undone, owner.notice != nil,
            let hint = NoticeFunding.parse(line.method), hint.agrees(with: NoticeFunding.parse(owner.line.method))
        else { return nil }
        return accounts.first { $0.id == owner.accountID && hint.accepts($0.kind) }
    }

    func decision(
        for line: StatementLine, account: ImportAccount?, deferred: Bool, now: Date
    ) -> ImportProposal.Decision? {
        guard document.scope != NoticeReceipt.scope, line.kind != .refund, let order = line.externalID,
            let matches = byOrder[order]
        else { return nil }
        guard matches.count == 1, let owner = matches.first, let proof = owner.notice else {
            return .review(.noticeConflict)
        }
        guard !owner.undone, owner.state == "accepted", owner.createdEntry, owner.hasActiveEntry,
            let id = owner.transactionID, let entry = entries[id], !entry.isReversed
        else { return .review(.noticeReversed) }
        guard document.scope == FamiliarMerchants.defaultScope else { return .review(.candidate) }
        if let reason = line.reason { return .review(reason) }
        guard line.kind.ordinary == .expense, line.direction == .outgoing,
            entry.kind == .expense, !entry.historical, line.amountFen == owner.line.amountFen,
            entry.amountFen == line.amountFen
        else { return .review(.noticeConflict) }
        guard let account, !line.method.contains("••••"), line.method != "未注明方式" else {
            return .review(.missingAccount)
        }
        guard account.id == owner.accountID, entry.draft.accountID == account.id else {
            return .review(.noticeConflict)
        }
        guard let method = NoticeFunding.parse(line.method), let original = NoticeFunding.parse(owner.line.method),
            method.accepts(account.kind), original.accepts(account.kind), method.agrees(with: original),
            !accounts.contains(where: {
                $0.id != account.id && ($0.matches(method: line.method) || method.matches($0))
            })
        else { return .review(.noticeConflict) }
        if let current = NoticeFunding.parse(account.name),
            !current.accepts(account.kind) || !current.agrees(with: original)
        {
            return .review(.noticeConflict)
        }
        if line.date > now { return .review(.future) }
        if line.dateOnly { return .review(.uncertainDate) }
        let bank = document.source == .bank
        let time = bank ? proof.bankSeconds : owner.line.seconds
        let (channel, merchant) = bank ? StatementSource.bankCounterparty(line.merchant) : (nil, line.merchant)
        guard line.identifiedMerchant, merchant == owner.line.merchant,
            channel == nil || channel == owner.source, abs(time - line.seconds) <= 120,
            !(links[id] ?? []).contains(where: { $0.scope != NoticeReceipt.scope && $0.source == document.source })
        else { return .review(.noticeConflict) }
        // A corroborating image carries the same event ID as the official
        // export. Do not occupy that ID or let an image settle the charge.
        if document.fromImage { return .duplicate }
        return deferred ? .review(.manual) : .match(id)
    }
}
