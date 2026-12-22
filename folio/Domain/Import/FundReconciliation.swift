import Foundation

/// Part of the reviewed proposal. A change in the item, its remaining amount or
/// the original purchase must invalidate the preview before any money moves.
struct FundSettlement: Equatable, Sendable {
    let itemID: String
    let kind: FundKind
    let amountFen: Int64
    let businessDay: String
    let expenseID: String?

    init(_ item: FundItem) {
        itemID = item.id
        kind = item.kind
        amountFen = item.remainingFen
        businessDay = item.businessDay
        expenseID = item.expenseID
    }

    var releasedFen: Int64 { kind.reservesFunds ? amountFen : 0 }
}

/// A typed platform reference identifies the user's request. A resemblance
/// without a shared reference can stop an extra posting, never authorize one.
struct FundReconciliation {
    private let orders: [String: [FundItem]]
    private let pending: [String: [FundItem]]
    private let refundOrders: Set<String>
    private var consumed = Set<String>()
    private let source: StatementSource
    private let scope: String
    private let formal: Bool

    init(document: StatementDocument, funds: [FundItem]) {
        source = document.source
        scope = document.scope
        formal = document.scope == FamiliarMerchants.defaultScope && !document.fromImage
        orders = Dictionary(
            grouping: funds.filter { $0.provider == document.source && $0.orderHash != nil },
            by: { $0.orderHash ?? "" })
        pending = Dictionary(grouping: funds.filter(\.isOpen), by: \.accountID)
        refundOrders = Set(document.lines.compactMap { $0.kind == .refund ? $0.externalID : nil })
    }

    mutating func reconcile(
        _ proposal: inout ImportProposal, account: ImportAccount?, planner: ImportPlanner,
        creditLeft: Int64?, now: Date
    ) {
        switch proposal.decision {
        case .post, .match, .review(.overLimit), .review(.refund), .review(.candidate), .review(.bill): break
        default: return
        }
        let line = proposal.line
        guard let hash = line.externalID, let account, !proposal.historical, !line.dateOnly, line.date <= now,
            !line.method.contains("••••"), line.amountFen > 0
        else { return }
        let sameOrder = orders[hash, default: []]
        // Bank exports can describe one return as both a refund and an ordinary credit.
        // The original debit may legitimately share the same reference.
        if line.kind == .credit && (refundOrders.contains(hash) || sameOrder.contains { $0.kind == .refund }) {
            proposal.decision = .review(.candidate)
            return
        }
        let references = sameOrder.filter { ($0.kind == .refund) == (line.kind == .refund) }
        let open = references.filter(\.isOpen)
        guard let item = open.first else {
            if let recorded = references.first(where: { $0.settledFen > 0 }) {
                // A manually settled charge can appear days later. Never add it a second time.
                let events = recorded.events.filter { !$0.reversed && $0.amountFen == line.amountFen }
                if formal, events.count == 1, let target = events[0].transactionID,
                    let entry = planner.entries.first(where: { $0.id == target }),
                    entry.draft.accountID == account.id, entry.kind == recorded.kind.entryKind,
                    !entry.isReversed, !entry.historical, line.day >= recorded.businessDay,
                    validDirection(line, kind: recorded.kind),
                    !planner.evidence.contains(where: {
                        $0.transactionID == target && !$0.undone && $0.source == source && $0.scope == scope
                    }), !proposal.isMatch || proposal.decision == .match(target)
                {
                    proposal.decision = .match(target)
                } else if !proposal.isMatch {
                    proposal.decision = .review(.candidate)
                }
            } else if proposal.decision == .post
                && pending[account.id, default: []].contains(where: {
                    resembles($0, line: line)
                })
            {
                proposal.decision = .review(.candidate)
            }
            return
        }
        guard open.count == 1, item.accountID == account.id, item.businessDay <= line.day,
            !consumed.contains(item.id), validDirection(line, kind: item.kind),
            line.amountFen <= item.remainingFen,
            line.amountFen == item.remainingFen || [.hold, .preauthorization, .refund].contains(item.kind),
            formal || (scope == NoticeReceipt.scope && item.kind.reservesFunds)
        else {
            proposal.decision = .review(.candidate)
            proposal.settlesNotice = false
            return
        }
        if item.kind == .refund {
            guard proposal.decision == .review(.refund), formal, item.settledFen == 0,
                let original = planner.entries.first(where: { $0.id == item.expenseID }),
                !original.historical, let evidence = proposal.refundEvidence(document: planner.document),
                evidence.canRefund(original),
                evidence.potentialReturn(
                    for: original, in: planner.entries,
                    linked: Dictionary(grouping: planner.evidence.filter { !$0.undone && $0.transactionID != nil }) {
                        $0.transactionID ?? ""
                    }) == nil
            else { return }
            proposal.decision = .post
        } else if case .match(let id) = proposal.decision {
            guard let existing = planner.entries.first(where: { $0.id == id }), !existing.settlesFund,
                !existing.hasExpenseArrangement,
                existing.draft.accountID == item.accountID, existing.businessDay >= item.businessDay,
                !existing.historical, existing.kind == item.kind.entryKind, existing.amountFen == line.amountFen
            else { return }
        } else if proposal.decision == .review(.overLimit)
            || (proposal.decision == .review(.bill) && item.billID != nil)
        {
            guard item.kind.reservesFunds, line.amountFen - item.amountFen <= (creditLeft ?? 0) else { return }
            proposal.decision = .post
        } else if proposal.decision != .post {
            return
        }
        proposal.settlement = FundSettlement(item)
        consumed.insert(item.id)
    }

    private func validDirection(_ line: StatementLine, kind: FundKind) -> Bool {
        if kind == .refund { return line.confirmedRefund && line.direction == .incoming }
        return line.reason == nil && line.kind.ordinary == kind.entryKind
            && line.direction == (kind == .income ? .incoming : .outgoing)
    }

    private func resembles(_ item: FundItem, line: StatementLine) -> Bool {
        guard item.businessDay <= line.day, item.provider != source || item.orderHash == nil else { return false }
        let merchant = source == .bank ? StatementSource.bankCounterparty(line.merchant).merchant : line.merchant
        let sameName = item.merchant == merchant || item.merchant == line.merchant
        let smallerCapture =
            [.preauthorization, .hold, .deposit, .refund].contains(item.kind)
            && line.amountFen < item.remainingFen && sameName
        guard
            smallerCapture
                || (line.amountFen == item.remainingFen
                    && (sameName || abs(item.startedAt.timeIntervalSince(line.date)) <= 120))
        else { return false }
        if item.kind == .deposit { return true }
        if item.kind == .refund { return line.direction == .incoming }
        return item.kind.entryKind == line.kind.ordinary
    }
}

extension ImportProposal {
    /// Only the difference between a charge and the hold it replaces consumes more capacity.
    func applyingCreditChange(to available: Int64) throws -> Int64 {
        var change = settlement?.releasedFen ?? 0
        if decision == .post {
            change += line.kind == .refund ? line.amountFen : -line.amountFen
        }
        let (result, overflow) = available.addingReportingOverflow(change)
        guard !overflow, result >= 0 else { throw ImportError.stale }
        return result
    }

    func refundEvidence(document: StatementDocument) -> ImportEvidence? {
        guard line.kind == .refund, line.confirmedRefund else { return nil }
        return ImportEvidence(
            batchID: "", source: document.source, scope: document.scope, line: line, accountID: accountID,
            reason: .refund, conflictsWith: nil, acceptedVersionFen: nil, linkID: nil, transactionID: nil,
            createdEntry: false, hasActiveEntry: false, state: "pending", undone: false)
    }
}
