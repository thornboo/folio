import Foundation

/// Only a reliable provider ID establishes identity. Other evidence can suggest an association.
struct ImportPlanner {
    let document: StatementDocument
    let accounts: [ImportAccount]
    let entries: [LedgerEntry]
    let bills: [PlannedBill]
    let evidence: [ImportEvidence]
    var ruleSources: Set<String> = []
    var imageBatches: Set<String> = []
    var funds: [FundItem] = []

    func preview(options: ImportOptions, now: Date = Date()) throws -> ImportPreview {
        let known = evidence.filter { $0.source == document.source && $0.scope == document.scope }
        let suggestions = suggestions(from: known)
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        var mapping: [String: String] = [:]
        for method in document.methods {
            let selected = options.accounts[method] ?? suggestions.accounts[method]
            if let selected, byID[selected] != nil { mapping[method] = selected }
        }

        let active = Set(known.filter { !$0.undone }.map(\.id))
        let otherScopes = Set(
            evidence.filter {
                $0.source == document.source && $0.scope != document.scope && $0.scope != NoticeReceipt.scope
                    && !$0.undone
            }.compactMap { $0.line.identity })
        var first: [String: String] = [:]
        for record in known where record.conflictsWith == nil {
            if let key = record.line.identity { first[key] = record.id }
        }
        let revised = Set(known.filter { $0.conflictsWith != nil }.compactMap { $0.line.identity })
        let selected = document.lines.filter { !options.excluded.contains($0.row) }
        let collision = Set(
            Dictionary(grouping: selected.filter { $0.identity != nil }, by: { $0.identity ?? "" })
                .filter { Set($0.value.map(\.id)).count > 1 }.keys)
        var matcher = Matcher(
            entries: entries, evidence: evidence, source: document.source, lines: selected, imageBatches: imageBatches)
        let notices = NoticeReconciliation(self)
        var tracking = FundReconciliation(document: document, funds: funds)
        func selection(_ line: StatementLine) -> ImportAccount? {
            // An explicit empty value means "keep for review" even when a
            // matching notification could supply an account for this order.
            if let id = options.rowAccounts[line.row] ?? options.accounts[line.method] ?? mapping[line.method] {
                return byID[id]
            }
            return notices.account(for: line)
        }
        if document.source == .bank {
            for line in selected where !active.contains(line.id) {
                matcher.noteTransfer(line, account: selection(line))
            }
            for item in evidence where item.source == .bank && item.isPending {
                matcher.noteTransfer(item.line, account: item.accountID.flatMap { byID[$0] })
            }
        }
        let billAmounts = Set(bills.map(\.amountFen))
        var seen = active
        var creditLeft = Dictionary(
            uniqueKeysWithValues: accounts.compactMap { a in a.availableCredit.map { (a.id, $0) } })
        var items: [ImportProposal] = []
        var expenses: Int64 = 0
        var income: Int64 = 0

        for line in document.lines {
            let account = selection(line)
            let category: String?
            if let explicit = options.categories[line.row] {
                category = cleaned(explicit)
            } else if !line.identifiedMerchant || !RuleSource.identified(line.merchant, provider: document.source) {
                category = line.category
            } else if let account, line.kind.ordinary == .expense, !ruleSources.isEmpty,
                ruleSources.contains(RuleSource.key(account.id, document.source, document.scope, line.merchant))
            {
                // RuleImport applies only after a separate grant and quota check.
                category = line.transactionCategory
            } else {
                category = account.flatMap { suggestions.categories[line.categoryKey(account: $0.id)] } ?? line.category
            }
            var proposal = ImportProposal(
                line: line, accountID: account?.id, category: category,
                decision: .excluded, conflictsWith: nil)
            if options.excluded.contains(line.row) {
                items.append(proposal)
                continue
            }
            if !seen.insert(line.id).inserted {
                proposal.decision = .duplicate
            } else if let key = line.identity, let original = first[key], original != line.id {
                proposal = ImportProposal(
                    line: line, accountID: account?.id, category: category, decision: .review(.conflict),
                    conflictsWith: original)
            } else {
                if let key = line.identity { first[key] = line.id }
                if let key = line.identity, otherScopes.contains(key) {
                    proposal.decision = .review(.candidate)
                } else if let key = line.identity, collision.contains(key) || revised.contains(key) {
                    proposal.decision = .review(.conflict)
                } else if document.fromImage, options.reviewReasons[line.row] == .candidate,
                    notices.decision(for: line, account: account, deferred: false, now: now) == .duplicate
                {
                    proposal.decision = .duplicate
                } else if let reason = options.reviewReasons[line.row] {
                    proposal.decision = .review(reason)
                } else if let decision = notices.decision(
                    for: line, account: account, deferred: options.reviewAll || options.deferred.contains(line.row),
                    now: now
                ) {
                    proposal.decision = decision
                    proposal.settlesNotice = proposal.isMatch
                } else {
                    proposal.decision = Self.decide(
                        line, account: account, now: now, matcher: matcher,
                        bills: billAmounts, creditLeft: creditLeft,
                        deferred: options.reviewAll || options.deferred.contains(line.row),
                        includeHistory: options.includeHistory)
                }
            }
            if let account, !account.kind.isCredit && account.includesInOpening(day: line.day, seconds: line.seconds) {
                proposal.historical = true
            }
            if !options.reviewAll, !options.deferred.contains(line.row),
                options.reviewReasons[line.row] == nil
            {
                // A tracked receipt or reimbursement may already be in the journal.
                if proposal.decision == .post, !proposal.historical,
                    let account, matcher.mirrorsLinkedIncome(line, account: account)
                {
                    proposal.decision = .review(.candidate)
                }
                tracking.reconcile(
                    &proposal, account: account, planner: self,
                    creditLeft: account.flatMap { creditLeft[$0.id] }, now: now)
                if proposal.decision == .post, line.kind.ordinary == .expense, let account,
                    matcher.mirrorsSettlement(line, account: account.id, since: proposal.settlement?.businessDay)
                {
                    proposal.decision = .review(.candidate)
                    proposal.settlement = nil
                }
            }
            if let id = account?.id, let left = creditLeft[id] {
                creditLeft[id] = try proposal.applyingCreditChange(to: left)
            }
            if proposal.decision == .post {
                if line.kind == .credit {
                    income = try sumFen(income, line.amountFen)
                } else if line.kind != .refund {
                    expenses = try sumFen(expenses, line.amountFen)
                }
            }
            items.append(proposal)
        }
        return ImportPreview(
            document: document, options: options, accounts: mapping, items: items,
            expenseFen: expenses, incomeFen: income)
    }

    private static func decide(
        _ line: StatementLine, account: ImportAccount?, now: Date, matcher: Matcher, bills: Set<Int64>,
        creditLeft: [String: Int64], deferred: Bool, includeHistory: Bool
    ) -> ImportProposal.Decision {
        if let reason = line.reason { return .review(reason) }
        guard let kind = line.kind.ordinary else { return .review(.unclearFlow) }
        guard line.date <= now else { return .review(.future) }
        guard let account, !line.method.contains("••••"), !account.kind.isCredit || kind == .expense
        else { return .review(.missingAccount) }
        let historical = account.includesInOpening(day: line.day, seconds: line.seconds)
        guard !historical || (includeHistory && !account.kind.isCredit) else {
            return .review(.beforeOpening)
        }
        guard line.externalID != nil else { return .review(.missingID) }
        guard !line.dateOnly else { return .review(.uncertainDate) }
        if deferred { return .review(.manual) }
        if let match = matcher.check(line, account: account) { return match }
        if !historical && kind == .expense && bills.contains(line.amountFen) {
            return .review(.bill)
        }
        if let left = creditLeft[account.id], left < line.amountFen { return .review(.overLimit) }
        return .post
    }

    /// Only infer a mapping from unambiguous local history. Never reuse an unspecified payment method.
    private func suggestions(from known: [ImportEvidence]) -> (accounts: [String: String], categories: [String: String])
    {
        let byID = Dictionary(uniqueKeysWithValues: entries.filter { !$0.isReversed }.map { ($0.id, $0) })
        var methods: [String: Set<String>] = [:]
        var merchantCategories: [String: Set<String>] = [:]
        for item in known where !item.undone {
            guard let transaction = item.transactionID, let entry = byID[transaction],
                item.line.kind.ordinary == entry.kind
            else { continue }
            if item.line.method != "未注明方式", !item.line.method.contains("••••") {
                methods[item.line.method, default: []].insert(entry.draft.accountID)
            }
            // A linked bank receipt is not a second choice of category. Batch confirmations
            // only apply to selected rows, and a root label cannot round-trip a child ID.
            if item.createdEntry, item.line.identifiedMerchant, let category = entry.category,
                RuleSource.identified(item.line.merchant, provider: document.source),
                let detail = entry.classification, detail.locked, !detail.agentAssigned,
                !detail.isSubcategory, !detail.archived
            {
                merchantCategories[item.line.categoryKey(account: entry.draft.accountID), default: []].insert(category)
            }
        }
        for method in document.methods where methods[method] == nil && method != "未注明方式" {
            for account in accounts where account.matches(method: method) {
                methods[method, default: []].insert(account.id)
            }
        }
        return (
            methods.compactMapValues { $0.count == 1 ? $0.first : nil },
            merchantCategories.compactMapValues { $0.count == 1 ? $0.first : nil }
        )
    }
}

extension LedgerEntry {
    /// A recovery may be reported by either the payment platform or its funding bank.
    func reviewsCredit(from source: StatementSource) -> Bool {
        isExpenseRecovery || (source == .bank && linkedIncome != nil)
    }
}

extension StatementLine {
    /// Normalize both business days to UTC midnight so the entire third day remains eligible.
    func matchesLinkedIncome(_ entry: LedgerEntry, accountID: String?) -> Bool {
        guard kind == .credit, direction == .incoming, entry.kind == .income,
            !entry.isReversed, !entry.historical, entry.draft.accountID == accountID, entry.amountFen == amountFen,
            let received = CreditCycle.date(entry.businessDay, timeZone: .gmt),
            let posted = CreditCycle.date(day, timeZone: .gmt)
        else { return false }
        return abs(received.timeIntervalSince(posted)) <= 3 * 86400
    }

    func resemblesReceipt(_ other: StatementLine) -> Bool {
        amountFen == other.amountFen && id != other.id
            && (nearReceipt(other.date, merchant: other.merchant) || ((dateOnly || other.dateOnly) && day == other.day))
    }

    /// Card notifications and wallet receipts can straddle midnight. Longer
    /// delays need a matching merchant and only ever trigger manual review.
    func nearReceipt(_ time: Date, merchant name: String?) -> Bool {
        let delay = abs(time.timeIntervalSince(date))
        return delay <= 120 || (delay <= 600 && !merchant.isEmpty && merchant == name)
    }

    fileprivate var identity: String? {
        externalID.map { (kind == .refund ? "refund:" : "transaction:") + $0 }
    }
    fileprivate func categoryKey(account: String) -> String { account + ":" + kind.rawValue + ":" + merchant }
}

/// Time and price alone never cause a merge. A unique bank/payment pair also needs
/// the same real account, merchant and direction, and independent provider IDs.
private struct Matcher {
    struct Key: Hashable {
        let day: String
        let amount: Int64
    }
    let source: StatementSource
    let byAmount: [Key: [LedgerEntry]]
    let charges: [Int64: [LedgerEntry]]
    private let linkedIncome: [Int64: [LedgerEntry]]
    let links: [String: [ImportEvidence]]
    let counts: [Key: Int]
    let pending: [Key: [ImportEvidence]]
    let imagesByAmount: [Int64: [StatementLine]]
    private var pendingLegs: [Key: [StatementLine.Direction: Set<String>]] = [:]

    init(
        entries: [LedgerEntry], evidence: [ImportEvidence], source: StatementSource, lines: [StatementLine],
        imageBatches: Set<String>
    ) {
        self.source = source
        charges = Dictionary(grouping: entries.filter { !$0.isReversed && $0.kind == .expense }, by: \.amountFen)
        linkedIncome = Dictionary(grouping: entries.filter { $0.reviewsCredit(from: source) }, by: \.amountFen)
        let images = evidence.filter {
            !$0.undone && $0.state != "ignored" && imageBatches.contains($0.batchID)
        }
        imagesByAmount = Dictionary(grouping: images.map(\.line), by: \.amountFen)
        byAmount = Dictionary(grouping: entries.filter { !$0.isReversed }) {
            Key(day: $0.businessDay, amount: $0.amountFen)
        }
        links = Dictionary(grouping: evidence.filter { $0.transactionID != nil && !$0.undone }) {
            $0.transactionID ?? ""
        }
        pending = Dictionary(grouping: evidence.filter { $0.isPending && $0.source != source }) {
            Key(day: $0.line.day, amount: $0.line.amountFen)
        }
        // Overlapping exports can repeat the same bank reference many times.
        counts = Dictionary(grouping: lines) { Key(day: $0.day, amount: $0.amountFen) }
            .mapValues { Set($0.map(\.id)).count }
    }

    /// Index both file orders before deciding whether an ordinary-looking bank receipt is new income.
    mutating func noteTransfer(_ line: StatementLine, account: ImportAccount?) {
        guard line.kind == .transfer, let account, !account.kind.isCredit, let flow = line.direction else { return }
        let opposite: StatementLine.Direction = flow == .incoming ? .outgoing : .incoming
        let key = Key(day: line.day, amount: line.amountFen)
        pendingLegs[key, default: [:]][opposite, default: []].insert(account.id)
    }

    func check(_ line: StatementLine, account: ImportAccount) -> ImportProposal.Decision? {
        // OCR may misread one digit of an order number. A subsequent statement
        // should flag a nearby photo, even if that photo still awaits review.
        if imagesByAmount[line.amountFen]?.contains(where: line.resemblesReceipt) == true {
            return .review(.candidate)
        }
        let accountID = account.id
        let key = Key(day: line.day, amount: line.amountFen)
        if !account.kind.isCredit, let direction = line.direction, let cards = pendingLegs[key]?[direction],
            cards.count > 1 || !cards.contains(accountID)
        {
            return .review(.candidate)
        }
        if pending[key]?.contains(where: { other in
            guard other.line.direction == nil || other.line.direction == line.direction else { return false }
            return line.resemblesReceipt(other.line) || other.line.merchant == line.merchant
                || bankProof(line, other: other) != nil
        }) == true {
            return .review(.candidate)
        }
        var candidates = byAmount[key] ?? []
        let calendar = Calendar(identifier: .gregorian)
        for offset in [-1, 1] {
            guard let date = calendar.date(byAdding: .day, value: offset, to: line.date) else { continue }
            let adjacent = Key(day: BusinessDay.local(date), amount: line.amountFen)
            if pending[adjacent]?.contains(where: {
                $0.line.direction == line.direction
                    && (abs($0.line.date.timeIntervalSince(line.date)) <= 120
                        || ($0.accountID == accountID && bankProof(line, other: $0) != nil))
            }) == true {
                return .review(.candidate)
            }
            for entry in byAmount[adjacent] ?? [] {
                if abs(entry.occurredAt.timeIntervalSince(line.date)) <= 120 {
                    candidates.append(entry)
                } else if source == .bank, entry.kind == line.kind.ordinary, entry.draft.accountID == accountID,
                    entry.legacyOrigins.contains(where: {
                        LegacyMatches.sameMerchant($0.merchant ?? $0.memo, bank: line.merchant)
                    })
                {
                    return .review(.candidate)
                } else if entry.draft.accountID == accountID, entry.kind == line.kind.ordinary,
                    let linked = links[entry.id], !linked.contains(where: { $0.source == source }),
                    linked.contains(where: { bankProof(line, other: $0) != nil })
                {
                    // The posting date on a card statement can differ from the
                    // purchase date. Delayed settlement is never proof of identity.
                    return .review(.candidate)
                }
            }
        }
        let possible = candidates.filter { entry in
            if entry.financingDirection != nil {
                guard line.matchesFinancing(entry, accountID: accountID) else { return false }
            } else if entry.kind != line.kind.ordinary && entry.kind != .transfer && entry.kind != .repayment
                && !(line.kind == .credit && entry.kind == .refund)
            {
                return false
            }
            let linked = links[entry.id] ?? []
            if linked.contains(where: { $0.notice != nil && line.resemblesReceipt($0.line) }) { return true }
            // Each leg of a bank transfer can have a different reference. Review only the missing leg.
            if source == .bank, entry.kind == .transfer, let direction = line.direction,
                (direction == .incoming ? entry.draft.destinationID : entry.draft.accountID) == accountID,
                !linked.contains(where: { $0.source == source && $0.line.direction == direction })
            {
                return true
            }
            return !distinctOrder(line, from: entry)
        }
        guard !possible.isEmpty else { return nil }
        guard possible.count == 1, counts[key] == 1, let entry = possible.first,
            entry.businessDay == key.day, entry.draft.accountID == accountID, entry.kind == line.kind.ordinary,
            abs(entry.occurredAt.timeIntervalSince(line.date)) <= 120,
            let sources = links[entry.id], sources.count == 1, let other = sources.first,
            other.notice == nil, other.state == "accepted", other.accountID == accountID, other.conflictsWith == nil,
            other.line.kind.ordinary == line.kind.ordinary, other.line.direction == line.direction,
            other.line.externalID != nil, !other.line.dateOnly, other.line.day == key.day,
            abs(other.line.date.timeIntervalSince(line.date)) <= 120, bankProof(line, other: other) == .merchant
        else { return .review(.candidate) }
        return .match(entry.id)
    }

    /// Different reliable references from the same provider identify independent transactions.
    private func distinctOrder(_ line: StatementLine, from entry: LedgerEntry) -> Bool {
        links[entry.id, default: []].contains {
            $0.source == source && $0.line.externalID != nil && $0.line.externalID != line.externalID
        }
    }

    func mirrorsLinkedIncome(_ line: StatementLine, account: ImportAccount) -> Bool {
        guard line.kind == .credit, account.kind.canIncludeInCash else { return false }
        return linkedIncome[line.amountFen, default: []].contains {
            line.matchesLinkedIncome($0, accountID: account.id)
                && (line.externalID == nil || !distinctOrder(line, from: $0))
        }
    }

    /// A bank may post the final capture several days after the wallet. The actual
    /// charge can be smaller than the authorization. Leave delayed pairs for review.
    func mirrorsSettlement(_ line: StatementLine, account: String, since: String?) -> Bool {
        charges[line.amountFen, default: []].contains { entry in
            guard entry.draft.accountID == account, !entry.historical else { return false }
            if let since {
                guard entry.businessDay >= since else { return false }
            } else {
                guard entry.settlesFund, abs(entry.occurredAt.timeIntervalSince(line.date)) <= 7 * 86400 else {
                    return false
                }
            }
            return links[entry.id]?.contains { other in
                other.state == "accepted" && other.line.direction == .outgoing
                    && bankProof(line, other: other) == .merchant
            } == true
        }
    }

    private enum BankProof { case channel, merchant }

    /// Only remove a bank's explicit routing label. The complete counterparty
    /// after that label still has to match the wallet merchant exactly.
    private func bankProof(_ line: StatementLine, other: ImportEvidence) -> BankProof? {
        guard (source == .bank) != (other.source == .bank) else { return nil }
        let bank = source == .bank ? line : other.line
        let wallet = source == .bank ? other.line : line
        let provider = source == .bank ? other.source : source
        let (route, merchant) = StatementSource.bankCounterparty(bank.merchant)
        guard route == nil || route == provider else { return nil }
        guard bank.identifiedMerchant, wallet.identifiedMerchant, merchant.count >= 2, merchant == wallet.merchant,
            RuleSource.identified(bank.merchant, provider: .bank),
            RuleSource.identified(wallet.merchant, provider: provider),
            !StatementSource.bankRoutes.contains(where: { merchant == $0.0 || merchant.hasPrefix($0.0 + "-") })
        else { return route == nil ? nil : .channel }
        return .merchant
    }
}

extension StatementSource {
    fileprivate static let bankRoutes: [(String, StatementSource)] = [
        ("财付通-微信支付", .wechat), ("微信支付", .wechat), ("财付通", .wechat),
        ("支付宝", .alipay), ("云闪付", .unionPay),
    ]

    static func bankCounterparty(_ text: String) -> (channel: StatementSource?, merchant: String) {
        for (prefix, platform) in bankRoutes where text.hasPrefix(prefix) {
            let suffix = text.dropFirst(prefix.count)
            guard suffix.isEmpty || suffix.first.map({ "-－—:：".contains($0) }) == true else { continue }
            return (platform, suffix.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        return (nil, text)
    }
}
