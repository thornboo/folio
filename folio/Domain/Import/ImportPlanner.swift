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
                $0.source == document.source && $0.scope != document.scope && !$0.undone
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
        func selection(_ line: StatementLine) -> ImportAccount? {
            (options.rowAccounts[line.row] ?? mapping[line.method]).flatMap { byID[$0] }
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
                } else if let reason = options.reviewReasons[line.row] {
                    proposal.decision = .review(reason)
                } else {
                    proposal.decision = Self.decide(
                        line, account: account, now: now, matcher: matcher,
                        bills: billAmounts, creditLeft: creditLeft,
                        deferred: options.reviewAll || options.deferred.contains(line.row),
                        includeHistory: options.includeHistory)
                }
            }
            if let account, !account.kind.isCredit && line.day < account.openingDay {
                proposal.historical = true
            }
            if proposal.decision == .post {
                if line.kind == .credit {
                    income = try sumFen(income, line.amountFen)
                } else {
                    expenses = try sumFen(expenses, line.amountFen)
                    if let id = account?.id, let left = creditLeft[id] { creditLeft[id] = left - line.amountFen }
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
        guard line.day >= account.openingDay || (includeHistory && !account.kind.isCredit) else {
            return .review(.beforeOpening)
        }
        guard line.externalID != nil else { return .review(.missingID) }
        guard !line.dateOnly else { return .review(.uncertainDate) }
        if deferred { return .review(.manual) }
        if let match = matcher.check(line, account: account) { return match }
        if line.day >= account.openingDay && kind == .expense && bills.contains(line.amountFen) {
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

extension StatementLine {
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
    let links: [String: [ImportEvidence]]
    let counts: [Key: Int]
    let imagesByAmount: [Int64: [StatementLine]]
    private var pendingLegs: [Key: [StatementLine.Direction: Set<String>]] = [:]

    init(
        entries: [LedgerEntry], evidence: [ImportEvidence], source: StatementSource, lines: [StatementLine],
        imageBatches: Set<String>
    ) {
        self.source = source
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
        counts = Dictionary(grouping: lines) { Key(day: $0.day, amount: $0.amountFen) }.mapValues(\.count)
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
        var candidates = byAmount[key] ?? []
        for offset in [-120.0, 120.0] {
            let day = BusinessDay.local(line.date.addingTimeInterval(offset))
            if day != key.day {
                candidates += (byAmount[Key(day: day, amount: line.amountFen)] ?? []).filter {
                    abs($0.occurredAt.timeIntervalSince(line.date)) <= 120
                }
            }
        }
        let possible = candidates.filter { entry in
            guard
                entry.kind == line.kind.ordinary || entry.kind == .transfer || entry.kind == .repayment
                    || (line.kind == .credit && entry.kind == .refund)
            else {
                return false
            }
            let linked = links[entry.id] ?? []
            // Each leg of a bank transfer can have a different reference. Review only the missing leg.
            if source == .bank, entry.kind == .transfer, let direction = line.direction,
                (direction == .incoming ? entry.draft.destinationID : entry.draft.accountID) == accountID,
                !linked.contains(where: { $0.source == source && $0.line.direction == direction })
            {
                return true
            }
            // Distinct reliable order IDs from this provider are independent purchases.
            return !linked.contains {
                $0.source == source && $0.line.externalID != nil && $0.line.externalID != line.externalID
            }
        }
        guard !possible.isEmpty else { return nil }
        guard possible.count == 1, counts[key] == 1, let entry = possible.first,
            entry.businessDay == key.day, entry.draft.accountID == accountID, entry.kind == line.kind.ordinary,
            abs(entry.occurredAt.timeIntervalSince(line.date)) <= 120,
            let sources = links[entry.id], sources.count == 1, let other = sources.first,
            (source == .bank) != (other.source == .bank), other.line.externalID != nil, !other.line.dateOnly,
            line.merchant != source.name, other.line.merchant != other.source.name,
            !line.merchant.contains("••••"), line.merchant.count >= 2, line.merchant == other.line.merchant
        else { return .review(.candidate) }
        return .match(entry.id)
    }
}
