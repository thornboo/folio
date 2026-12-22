import Foundation

/// A snapshot-only result, deliberately not an ImportPreview or a posting grant.
struct PaymentNoticePreview: Sendable {
    static let maximumCount = 64
    enum Decision: Equatable, Sendable {
        case review(ImportReason)
        case recorded(String)
    }

    struct Candidate: Sendable {
        let notices: [PaymentNotice]
        let accountID: String?
        let decision: Decision

        var verifiedPair: Bool {
            guard decision == .review(.manual), notices.count == 2, accountID != nil,
                notices[1].channel == notices[0].source, notices[0].externalID != notices[1].externalID,
                let shop = notices[0].merchant, RuleSource.identified(shop, provider: notices[0].source)
            else { return false }
            return true
        }
    }

    let revision: UUID
    let candidates: [Candidate]
    let replays: Int
}

extension LedgerSnapshot {
    func previewPaymentNotices(_ input: [PaymentNotice]) throws -> PaymentNoticePreview {
        guard input.count <= PaymentNoticePreview.maximumCount else { throw ImportError.size }
        let ledger = NoticeLedger(self)
        var rows = [Observation]()
        var conflicts = Set<Int>()
        for notice in input {
            try Task.checkCancellation()
            if let previous = rows.firstIndex(where: { notice.sameOrder(as: $0.notice) }) {
                if let copy = rows.firstIndex(where: { notice.repeats($0.notice) }) {
                    if notice.receivedAt < rows[copy].notice.receivedAt {
                        rows[copy] = Observation(notice: notice, account: rows[copy].account)
                    }
                    continue
                }
                conflicts.insert(previous)
                conflicts.insert(rows.count)
            }
            let account = ledger.account(for: notice)
            rows.append(Observation(notice: notice, account: account))
        }

        // Build the whole set of possible links before pairing. A first match
        // would silently pick the wrong coffee if a second one arrived later.
        let neighbors = rows.indices.map { i in
            rows.indices.filter { i != $0 && rows[i].notice.possiblyRelated(to: rows[$0].notice) }
        }
        var grouped = Set<Int>()
        var candidates = [PaymentNoticePreview.Candidate]()
        for i in rows.indices where !grouped.contains(i) {
            let row = rows[i]
            var notices = [row.notice]
            if !conflicts.contains(i), neighbors[i].count == 1, let j = neighbors[i].first,
                !conflicts.contains(j), neighbors[j] == [i], row.canPair(with: rows[j])
            {
                grouped.insert(j)
                // Wallet is the primary receipt, regardless of delivery order.
                notices = row.notice.source == .bank ? [rows[j].notice, row.notice] : [row.notice, rows[j].notice]
            }
            let decision: PaymentNoticePreview.Decision =
                conflicts.contains(i)
                ? .review(.conflict)
                : ledger.check(notices, account: row.account, ambiguous: notices.count == 1 && !neighbors[i].isEmpty)
            if notices.count > 1, decision == .review(.conflict) {
                // An existing link contradicts the proposed pair. Keep both
                // observations visible rather than hiding one behind the other.
                for notice in notices {
                    candidates.append(.init(notices: [notice], accountID: row.account?.id, decision: decision))
                }
            } else {
                candidates.append(.init(notices: notices, accountID: row.account?.id, decision: decision))
            }
        }
        return .init(revision: revision, candidates: candidates, replays: input.count - rows.count)
    }
}

private struct Observation {
    let notice: PaymentNotice
    let account: ImportAccount?

    func canPair(with other: Self) -> Bool {
        let a = notice
        let b = other.notice
        guard (a.source == .bank) != (b.source == .bank), let account, account.id == other.account?.id,
            a.funding?.agrees(with: b.funding) == true,
            a.externalID != nil, b.externalID != nil, let shop = a.merchant, shop == b.merchant,
            let first = a.occurredAt, let second = b.occurredAt,
            first <= a.receivedAt, second <= b.receivedAt, abs(first.timeIntervalSince(second)) <= 120,
            !account.includesInOpening(min(first, second))
        else { return false }
        let bank = a.source == .bank ? a : b
        let wallet = a.source == .bank ? b : a
        return bank.channel == nil || bank.channel == wallet.source
    }
}

extension PaymentNotice {
    fileprivate func sameOrder(as other: Self) -> Bool {
        source == other.source && externalID != nil && externalID == other.externalID
            && (event == .refund) == (other.event == .refund)
    }

    func repeats(_ other: Self) -> Bool {
        sameOrder(as: other) && event == other.event && amountFen == other.amountFen && channel == other.channel
            && occurredAt == other.occurredAt && merchant == other.merchant && funding == other.funding
    }

    fileprivate func possiblyRelated(to other: Self) -> Bool {
        guard event == .expense, other.event == .expense, amountFen == other.amountFen else { return false }
        if source == other.source {
            guard externalID == nil || other.externalID == nil else { return false }
        } else if source != .bank && other.source != .bank {
            return false
        }
        // Receipt time may prompt review but is never used for a positive match.
        let delay = abs((occurredAt ?? receivedAt).timeIntervalSince(other.occurredAt ?? other.receivedAt))
        return delay <= 120 || (delay <= 600 && merchant != nil && merchant == other.merchant)
    }
}

private struct NoticeLedger {
    let accounts: [ImportAccount]
    let entries: [String: LedgerEntry]
    let evidence: [ImportEvidence]
    let retired: [ImportEvidence]
    private var history = [StatementSource: [String: Set<String>]]()

    init(_ snapshot: LedgerSnapshot) {
        accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
        retired = snapshot.imports.retiredNotices
        entries = Dictionary(uniqueKeysWithValues: snapshot.entries.filter { !$0.isReversed }.map { ($0.id, $0) })
        evidence = (snapshot.imports.linked.values.flatMap { $0 } + snapshot.imports.pending)
            .filter { !$0.undone && $0.state != "ignored" }
        for item in evidence where item.scope == FamiliarMerchants.defaultScope {
            guard item.state == "accepted", item.conflictsWith == nil,
                item.line.kind.ordinary == .expense, let id = item.transactionID, let entry = entries[id],
                entry.kind == .expense, item.accountID == entry.draft.accountID
            else { continue }
            history[item.source, default: [:]][item.line.method, default: []].insert(entry.draft.accountID)
        }
    }

    func account(for notice: PaymentNotice) -> ImportAccount? {
        guard let hint = notice.funding else { return nil }
        var ids = Set(accounts.filter { hint.matches($0) }.map(\.id))
        // History is scoped to an actual source and the default platform
        // account. A prior choice must not override a contradictory card label.
        for (method, mapped) in history[notice.source] ?? [:] where hint.agrees(with: NoticeFunding.parse(method)) {
            ids.formUnion(mapped)
        }
        guard ids.count == 1, let account = accounts.first(where: { ids.contains($0.id) }),
            hint.accepts(account.kind)
        else { return nil }
        if let label = NoticeFunding.parse(account.name),
            !label.accepts(account.kind) || !hint.agrees(with: label)
        {
            return nil
        }
        return account
    }

    func check(_ notices: [PaymentNotice], account: ImportAccount?, ambiguous: Bool) -> PaymentNoticePreview.Decision {
        let first = notices[0]
        switch first.event {
        case .refund: return .review(.refund)
        case .repayment: return .review(.repayment)
        case .transfer: return .review(.transfer)
        case .expense: break
        case .income, .unknown: return .review(.manual)
        }
        if let label = first.merchant, let reason = ImportReason.financing(in: label, flow: .outgoing, exact: true) {
            return .review(reason)
        }
        guard let account else { return .review(.missingAccount) }
        for notice in notices {
            guard let time = notice.occurredAt else { continue }
            if time > notice.receivedAt { return .review(.future) }
            if account.includesInOpening(time) { return .review(.beforeOpening) }
        }
        var recorded = Set<String>()
        var reversed = false
        var retained = false
        for notice in notices {
            guard let reference = notice.externalID else { continue }
            for item in retired where item.paymentOrder(from: notice.source) == reference {
                reversed = true
                if item.hasActiveEntry { retained = true }
            }
            for item in evidence where item.paymentOrder(from: notice.source) == reference {
                if item.notice != nil && item.state != "accepted" && item.reason == .reversed {
                    return .review(.reversed)
                }
                if item.reason == .noticeConflict || item.conflictsWith != nil { return .review(.conflict) }
                guard item.scope == FamiliarMerchants.defaultScope || item.notice != nil,
                    item.state == "accepted", let id = item.transactionID, let entry = entries[id]
                else { return .review(.candidate) }
                let line = item.line
                let (route, merchant) =
                    item.source == .bank
                    ? StatementSource.bankCounterparty(line.merchant) : (nil, line.merchant)
                guard entry.kind == .expense, entry.draft.accountID == account.id, item.accountID == account.id,
                    line.amountFen == notice.amountFen, entry.amountFen == notice.amountFen,
                    line.kind.ordinary == .expense,
                    route == nil || notice.channel == nil || route == notice.channel,
                    route == nil || notices.count == 1 || route == first.source,
                    notice.merchant == nil || merchant == notice.merchant
                else { return .review(.conflict) }
                guard let time = notice.occurredAt, !line.dateOnly else { return .review(.candidate) }
                let expected = notice.source == .bank ? item.notice?.bankSeconds ?? line.seconds : line.seconds
                guard abs(Double(expected) - time.timeIntervalSince1970) <= 120 else { return .review(.conflict) }
                recorded.insert(id)
            }
        }
        if recorded.count > 1 { return .review(.conflict) }
        if let id = recorded.first {
            // A different bank or wallet order already supports this entry.
            for item in evidence where item.transactionID == id && item.line.externalID != nil {
                if notices.contains(where: {
                    guard let order = item.paymentOrder(from: $0.source) else { return false }
                    return $0.externalID != order
                }) {
                    return .review(.conflict)
                }
            }
            return .recorded(id)
        }
        if reversed { return .review(retained ? .reversed : .noticeReversed) }

        let time = first.occurredAt ?? first.receivedAt
        if ambiguous
            || evidence.contains(where: { item in
                let line = item.line
                guard line.amountFen == first.amountFen, line.direction != .incoming else { return false }
                return line.nearReceipt(time, merchant: first.merchant)
                    || (line.dateOnly && line.day == BusinessDay.local(time))
            })
            || entries.values.contains(where: { entry in
                if let flow = entry.financingDirection {
                    guard flow == .outgoing && entry.draft.accountID == account.id else { return false }
                }
                guard entry.kind != .income && entry.kind != .refund && entry.amountFen == first.amountFen
                else { return false }
                return abs(entry.occurredAt.timeIntervalSince(time)) <= 120
                    || (entry.businessDay == BusinessDay.local(time) && entry.legacyOrigins.contains(where: \.dateOnly))
            })
        {
            return .review(.candidate)
        }
        if first.occurredAt == nil { return .review(.uncertainDate) }
        if first.externalID == nil { return .review(.missingID) }
        return .review(.manual)
    }
}

extension NoticeFunding {
    func accepts(_ kind: AccountKind) -> Bool {
        switch self {
        case .card(_, _, let type): (kind == .bank || kind == .creditCard) && (type == nil || type == kind)
        case .huabei: kind == .payLater
        case .wechatBalance, .alipayBalance: kind == .wallet
        case .yuebao: kind == .cashFund
        }
    }

    func matches(_ account: ImportAccount) -> Bool {
        guard accepts(account.kind) else { return false }
        if self == .huabei { return account.matches(method: "花呗") }
        return agrees(with: NoticeFunding.parse(account.name))
    }

    func agrees(with other: Self?) -> Bool {
        if case .card(let bank, let tail, let kind) = self,
            case .card(let otherBank, let otherTail, let otherKind) = other
        {
            return bank == otherBank && tail == otherTail && (kind == nil || otherKind == nil || kind == otherKind)
        }
        return self == other
    }
}
