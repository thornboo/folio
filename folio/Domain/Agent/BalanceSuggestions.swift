import Foundation

/// Local leads for manual review. IDs point to the original rows in the same ledger snapshot.
struct BalanceSuggestion: Identifiable, Sendable {
    enum Kind: String, Sendable { case missing, duplicate, amountMismatch, combination }

    let id: String
    let kind: Kind
    let entryIDs: [String]
    let evidenceIDs: [String]
    var count: Int { entryIDs.count + evidenceIDs.count }

    private init(_ kind: Kind, entries: [String] = [], evidence: [String] = []) {
        self.kind = kind
        entryIDs = entries.sorted()
        evidenceIDs = evidence.sorted()
        id = StatementValues.digest([kind.rawValue, String(entries.count)] + entryIDs + evidenceIDs)
    }

    static func candidates(
        account: BalanceAccount, differenceFen: Int64, since: Date?, asOf: Date,
        entries: [LedgerEntry], inbox: ImportInbox
    ) -> [BalanceSuggestion] {
        guard differenceFen != 0, differenceFen != .min, account.kind.canIncludeInCash || account.kind.isCredit
        else { return [] }
        // In cash terms an outgoing charge lowers the balance. The same charge increases net card debt.
        let delta = account.kind.isCredit ? -differenceFen : differenceFen
        let target = abs(delta)
        let start = since ?? .distantPast
        let active = entries.filter {
            !$0.historical && !$0.isReversed && $0.amountFen > 0 && $0.occurredAt <= asOf
                && ($0.draft.accountID == account.id || $0.draft.destinationID == account.id)
                && !account.includesInOpening(day: $0.businessDay, seconds: Int64($0.occurredAt.timeIntervalSince1970))
        }
        let byAmount = Dictionary(grouping: active, by: \.amountFen)
        let pending = inbox.pending.filter {
            $0.accountID == account.id && $0.isPending && $0.transactionID == nil && $0.linkID == nil
                && !$0.hasActiveEntry && !$0.line.dateOnly && $0.line.amountFen > 0
                && $0.line.date > start && $0.line.date <= asOf && !account.includesInOpening($0.line.date)
        }.sorted { ($0.line.date, $0.id) > ($1.line.date, $1.id) }

        var results = [Self]()
        var unmatched = [ImportEvidence]()
        let limit = 8
        for event in pending {
            guard let kind = event.balanceKind, !account.kind.isCredit || kind != .income else { continue }
            let line = event.line
            // A revision is never a second purchase. Require the accepted order's actual active journal.
            if event.state == "conflict" || event.acceptedVersionFen != nil || event.conflictsWith != nil
                || event.noticeTargetID != nil || event.reason == .conflict || event.reason == .noticeConflict
            {
                let previous =
                    kind == .expense
                    ? line.amountFen.addingReportingOverflow(delta)
                    : line.amountFen.subtractingReportingOverflow(delta)
                guard !previous.overflow, previous.partialValue > 0,
                    event.acceptedVersionFen == nil || event.acceptedVersionFen == previous.partialValue
                else { continue }
                let originals = (byAmount[previous.partialValue] ?? []).filter { entry in
                    entry.kind == kind && entry.occurredAt > start && entry.refundedFen == 0
                        && (inbox.linked[entry.id] ?? []).contains { event.revises($0, entry: entry) }
                }
                if originals.count == 1, let original = originals.first {
                    results.append(Self(.amountMismatch, entries: [original.id], evidence: [event.id]))
                }
            } else if (kind == .expense) == (delta < 0), line.amountFen <= target,
                !event.alreadyRepresented(in: byAmount[line.amountFen] ?? [], linked: inbox.linked)
            {
                if line.amountFen == target {
                    guard !unmatched.contains(where: { event.mayRepeat($0) }) else { continue }
                    results.append(Self(.missing, evidence: [event.id]))
                    unmatched.append(event)
                } else if unmatched.count < 64, line.externalID != nil,
                    !unmatched.contains(where: { event.source == $0.source && event.mayRepeat($0) })
                {
                    unmatched.append(event)
                }
            }
            if results.count == limit { return results }
        }

        // Compare neighboring records for the same named counterparty, never just equal amounts.
        var previous = [String: LedgerEntry]()
        let exact = (byAmount[target] ?? []).sorted { ($0.occurredAt, $0.id) > ($1.occurredAt, $1.id) }
        for entry in exact {
            guard entry.occurredAt > start, entry.refundedFen == 0,
                entry.kind == .expense || entry.kind == .income || entry.kind == .refund,
                (entry.kind == .expense) == (delta > 0)
            else { continue }
            let links = inbox.linked[entry.id] ?? []
            guard let name = merchant(entry, links: links) else { continue }
            let key = entry.kind.rawValue + ":" + name
            guard let other = previous.updateValue(entry, forKey: key),
                entry.id != other.id, other.originalExpenseID == entry.originalExpenseID,
                other.occurredAt.timeIntervalSince(entry.occurredAt) <= 120,
                !links.contains(where: { event in
                    (inbox.linked[other.id] ?? []).contains { event.distinctOrder(from: $0) }
                })
            else { continue }
            results.append(Self(.duplicate, entries: [entry.id, other.id]))
            if results.count == limit { return results }
        }

        // Bound the search to recent, independently numbered observations. Compare by subtraction
        // so even a very large pair cannot overflow while testing an unrelated balance.
        var pairs = [(ImportEvidence, ImportEvidence)]()
        for (index, event) in unmatched.enumerated() where event.line.amountFen < target {
            for other in unmatched.prefix(index) where other.line.amountFen == target - event.line.amountFen {
                guard
                    event.distinctOrder(from: other)
                        || (event.source != other.source && event.line.amountFen != other.line.amountFen
                            && !event.line.nearReceipt(other.line.date, merchant: other.line.merchant))
                else { continue }
                guard
                    !pairs.contains(where: { a, b in
                        (event.mayRepeat(a) && other.mayRepeat(b)) || (event.mayRepeat(b) && other.mayRepeat(a))
                    })
                else { continue }
                pairs.append((event, other))
                results.append(Self(.combination, evidence: [event.id, other.id]))
                if results.count == limit || pairs.count == 3 { return results }
            }
        }
        return results
    }

    private static func merchant(_ entry: LedgerEntry, links: [ImportEvidence]) -> String? {
        guard !links.contains(where: { $0.line.dateOnly }) else { return nil }
        var names = Set<String>()
        for link in links where link.line.identifiedMerchant && !link.undone && link.state == "accepted" {
            let raw = link.line.merchant
            let name = link.source == .bank ? StatementSource.bankCounterparty(raw).merchant : raw
            if RuleSource.identified(name, provider: link.source),
                !StatementSource.allCases.contains(where: { $0.name == name })
            {
                names.insert(name)
            }
        }
        if !links.isEmpty { return names.count == 1 ? names.first : nil }
        guard let memo = cleaned(entry.memo), RuleSource.identified(memo, provider: .bank),
            !StatementSource.allCases.contains(where: { $0.name == memo }), !entry.kind.categories.contains(memo)
        else { return nil }
        return memo
    }
}

extension ImportEvidence {
    fileprivate var balanceKind: EntryKind? {
        guard
            line.externalID != nil
                || (line.identifiedMerchant && RuleSource.identified(line.merchant, provider: source))
        else { return nil }
        switch reason ?? line.reason {
        case .reversed, .noticeReversed, .unclearFlow, .unclearStatus, .beforeOpening, .future, .uncertainDate,
            .refundNotice, .noticePartner, .missingAccount, .imageAccount:
            return nil
        default: break
        }
        switch (line.kind, line.direction) {
        case (.debit, .outgoing), (.payment, .outgoing): return .expense
        case (.credit, .incoming): return .income
        case (.refund, .incoming): return .refund
        default: return nil
        }
    }

    fileprivate func revises(_ accepted: Self, entry: LedgerEntry) -> Bool {
        guard accepted.state == "accepted", !accepted.undone, accepted.transactionID == entry.id,
            accepted.accountID == accountID, accepted.line.amountFen == entry.amountFen,
            accepted.line.direction == line.direction, let order = line.externalID
        else { return false }
        if let noticeTargetID {
            return noticeTargetID == entry.id && accepted.notice != nil && accepted.paymentOrder(from: source) == order
        }
        return accepted.source == source && accepted.scope == scope && accepted.line.externalID == order
            && (accepted.line.kind == .refund) == (line.kind == .refund)
    }

    fileprivate func distinctOrder(from other: Self) -> Bool {
        guard source == other.source, scope == other.scope, let id = line.externalID,
            let second = other.line.externalID
        else { return false }
        return id != second
    }

    fileprivate func mayRepeat(_ other: Self) -> Bool {
        if id == other.id { return true }
        if source == other.source, let order = line.externalID, order == other.line.externalID { return true }
        return !distinctOrder(from: other) && line.resemblesReceipt(other.line)
    }

    fileprivate func alreadyRepresented(in entries: [LedgerEntry], linked: [String: [ImportEvidence]]) -> Bool {
        entries.contains { entry in
            let incoming = entry.kind == .income || entry.kind == .refund || entry.draft.destinationID == accountID
            guard incoming == (line.direction == .incoming) else { return false }
            let links = linked[entry.id] ?? []
            if links.contains(where: { mayRepeat($0) }) { return true }
            guard !links.contains(where: { distinctOrder(from: $0) }) else { return false }
            return line.nearReceipt(entry.occurredAt, merchant: entry.memo)
                || (links.contains(where: { $0.line.dateOnly }) && entry.businessDay == line.day)
        }
    }
}
