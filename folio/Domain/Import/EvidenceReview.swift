import Foundation

extension LedgerEntry {
    var financingDirection: StatementLine.Direction? {
        switch kind {
        case .loanDraw, .collection: .incoming
        case .loanOut: .outgoing
        case .repayment where financing != nil: .outgoing
        default: nil
        }
    }
}

extension StatementLine {
    func matchesFinancing(_ entry: LedgerEntry, accountID: String?) -> Bool {
        guard let direction, entry.financingDirection == direction, !entry.isReversed, !entry.historical,
            entry.draft.accountID == accountID, entry.businessDay == day, entry.amountFen == amountFen,
            kind != .refund
        else { return false }
        if kind == .repayment { return entry.kind == .repayment && entry.financing?.kind.isCredit == true }
        if let expected = reason?.financingKind { return entry.kind == expected }
        return true
    }
}

extension ImportEvidence {
    // Relinking can replace the review reason. An ordinary unknown row has no direction.
    var isFinancingEvidence: Bool {
        line.kind == .other
            && (line.direction != nil || reason?.financingKind != nil || line.reason?.financingKind != nil)
    }

    var canRecord: Bool {
        !hasActiveEntry && noticeTargetID == nil && acceptedVersionFen == nil && line.kind != .repayment
            && line.kind != .refund && !isFinancingEvidence
    }

    func canMatch(_ entry: LedgerEntry, supportedBy others: [ImportEvidence]) -> Bool {
        if let noticeTargetID, noticeTargetID != entry.id { return false }
        guard !entry.isReversed, entry.amountFen == line.amountFen, acceptedVersionFen == nil else { return false }
        if source == .bank, line.kind == .credit, entry.linkedIncome != nil {
            guard line.matchesPlannedIncome(entry, accountID: accountID) else { return false }
        } else if entry.businessDay != line.day && abs(entry.occurredAt.timeIntervalSince(line.date)) > 3 * 86400 {
            return false
        }
        if entry.kind != .transfer && (entry.kind != .repayment || entry.financing != nil),
            let external = line.externalID,
            others.contains(where: {
                $0.source == source && $0.scope == scope && $0.line.externalID != nil && $0.line.externalID != external
            })
        {
            return false
        }
        if entry.financingDirection != nil {
            return line.matchesFinancing(entry, accountID: accountID)
        }
        guard !isFinancingEvidence else { return false }
        switch line.kind {
        case .refund:
            guard entry.kind == .refund, accountID == nil || accountID == entry.draft.accountID else { return false }
        case .repayment: guard entry.kind == .repayment else { return false }
        default: break
        }
        switch entry.kind {
        case .expense: return line.direction != .incoming
        case .refund, .income: return line.direction != .outgoing
        case .repayment: return line.direction != .incoming || line.kind == .repayment
        case .transfer: return true
        case .loanDraw, .loanOut, .collection: return false
        }
    }

    func canRefund(_ entry: LedgerEntry) -> Bool {
        !hasActiveEntry && acceptedVersionFen == nil && line.kind == .refund && line.direction != .outgoing
            && (accountID == nil || accountID == entry.draft.accountID)
            && !entry.isReversed && entry.kind == .expense && entry.businessDay <= line.day
            && (line.dateOnly || entry.occurredAt <= line.date)
            && entry.amountFen - entry.refundedFen >= line.amountFen
    }

    /// An earlier bank file may have described the other leg as ordinary income or spending.
    /// Equal amounts alone never authorize reversing or merging either entry.
    func potentialTransferLegs(
        from: String, to: String, in entries: [LedgerEntry], linked: [String: [ImportEvidence]]
    ) -> [LedgerEntry] {
        guard source == .bank, line.kind == .transfer, let direction = line.direction,
            !from.isEmpty, !to.isEmpty, from != to
        else { return [] }
        let kind: EntryKind = direction == .outgoing ? .income : .expense
        let account = direction == .outgoing ? to : from
        let day = line.day
        return entries.filter { entry in
            guard entry.kind == kind, entry.draft.accountID == account, !entry.isReversed, !entry.historical,
                entry.businessDay == day, entry.amountFen == line.amountFen
            else { return false }
            return linked[entry.id]?.contains {
                $0.source == .bank && !$0.undone && $0.line.kind.ordinary == kind && $0.line.day == day
            } == true
        }
    }

    /// A bank credit may arrive first. Resolve that entry before crediting the same cash again.
    func potentialReturn(for original: LedgerEntry, in entries: [LedgerEntry], linked: [String: [ImportEvidence]])
        -> LedgerEntry?
    {
        entries.first { entry in
            guard !entry.isReversed, entry.kind == .income || entry.kind == .refund,
                entry.draft.accountID == original.draft.accountID, entry.amountFen == line.amountFen
            else { return false }
            if entry.kind == .refund, let external = line.externalID,
                linked[entry.id]?.contains(where: { other in
                    other.line.kind == .refund && other.source == source && other.scope == scope
                        && other.line.externalID != nil && other.line.externalID != external
                }) == true
            {
                return false
            }
            // A date-only bank credit has no reliable minute to compare. Treat
            // same-day cash as a possible return even when the wallet has a time.
            if line.dateOnly
                || linked[entry.id]?.contains(where: {
                    $0.source == .bank && !$0.undone && $0.state == "accepted" && $0.line.dateOnly
                }) == true
            {
                return entry.businessDay == line.day
            }
            return abs(entry.occurredAt.timeIntervalSince(line.date)) <= 120
        }
    }
}

extension ImportResolution {
    var fields: [String] {
        switch self {
        case .ignore: ["ignore"]
        case .match(let id, let fund): ["match", id] + (fund.map { ["fund", $0] } ?? [])
        case .record(let kind, let account, let category, let bill, let historical, let fund):
            ["record", kind.rawValue, account, category ?? "", bill?.id ?? "", String(historical)]
                + (fund.map { ["fund", $0] } ?? [])
        case .transfer(let from, let to): ["transfer", from, to]
        case .repay(let from, let statement): ["repay", from, statement]
        case .refund(let expense): ["refund", expense]
        }
    }
}
