import Foundation

/// File order and file names are not transaction identities. Keep ordinal
/// occurrences so two indistinguishable purchases can both be confirmed.
struct LegacyMatches {
    struct Identity {
        let fingerprint: String
        let sourceKey: String?
        let occurrence: Int
        let duplicate: String?
        let conflict: Bool
        let reassigned: Bool
    }

    private struct Key: Hashable {
        let day: String
        let amount: Int64
    }

    private struct Previous {
        let id: String
        let account: String
        let destination: String?
        let seconds: Int64
    }

    private var exact = [String: [Previous]]()
    private var numbered = [String: (fingerprint: String, id: String)]()
    private var occurrences = [String: Int]()
    private var journal = [Key: [LedgerEntry]]()
    private var pending = [Key: [ImportEvidence]]()
    private var bankMerchants = [String: [String]]()
    private var inFile = [Key: [LegacyItem]]()

    init(snapshot: LedgerSnapshot) {
        for entry in snapshot.entries where !entry.isReversed {
            for source in entry.legacyOrigins {
                let previous = Previous(
                    id: entry.id, account: entry.draft.accountID,
                    destination: entry.draft.destinationID, seconds: source.seconds)
                exact["\(source.fingerprint).\(source.occurrence)", default: []].append(previous)
                if let reference = source.sourceKey { numbered[reference] = (source.fingerprint, entry.id) }
            }
            journal[Key(day: entry.businessDay, amount: entry.amountFen), default: []].append(entry)
        }
        for event in snapshot.imports.pending where event.isPending {
            pending[Key(day: event.line.day, amount: event.line.amountFen), default: []].append(event)
        }
        for (id, links) in snapshot.imports.linked {
            for link in links where link.source == .bank && !link.undone && link.state == "accepted" {
                bankMerchants[id, default: []].append(link.line.merchant)
            }
        }
    }

    mutating func identify(
        _ row: LegacyRow, provider: LegacyProvider, source: String?, destination: String?,
        corrected: Date?
    ) -> Identity {
        let prefix = ["legacy-1", provider.rawValue, row.book ?? ""]
        let number = row.externalID.map { StatementValues.digest(prefix + [$0]) }
        var fields = prefix
        fields += [row.day, row.dateOnly ? "" : String(row.seconds), row.kind.rawValue, String(row.amountFen)]
        let labels: [String?] = [
            row.account, row.destination, row.category, row.subcategory, row.merchant, row.channel, row.memo,
            row.project, number,
        ]
        fields.append(contentsOf: labels.map { $0 ?? "" })
        let fingerprint = StatementValues.digest(fields + row.tags.sorted())
        let n = occurrences[fingerprint, default: 0]
        occurrences[fingerprint] = n + 1
        let prior = number.flatMap { numbered[$0] }
        let records = exact["\(fingerprint).\(n)"] ?? []
        let same = records.first { record in
            record.account == source && record.destination == destination
                && corrected.map { Int64($0.timeIntervalSince1970.rounded(.down)) == record.seconds } != false
        }
        return .init(
            fingerprint: fingerprint, sourceKey: number, occurrence: n,
            duplicate: prior?.fingerprint == fingerprint ? prior?.id : same?.id,
            conflict: prior != nil && prior?.fingerprint != fingerprint,
            reassigned: number == nil && !records.isEmpty && same == nil)
    }

    mutating func note(_ item: LegacyItem) {
        inFile[Key(day: item.row.day, amount: item.row.amountFen), default: []].append(item)
        if let reference = item.sourceKey {
            numbered[reference] = (item.fingerprint, "row-\(item.id)")
        }
    }

    func check(_ item: inout LegacyItem, choice: LegacyOptions.Choice?, reassigned: Bool) {
        let row = item.row
        let key = Key(day: row.day, amount: row.amountFen)
        let account = item.accountID
        let dest = item.destinationID
        let date = item.date
        let kind = row.kind
        let uncertainTime = row.dateOnly
        let calendar = Calendar(identifier: .gregorian)
        var entries = journal[key] ?? []
        var waiting = pending[key] ?? []
        let merchant = row.merchant ?? row.memo
        for offset in [-1, 1] {
            guard let adjacent = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
            let other = Key(day: BusinessDay.local(adjacent), amount: row.amountFen)
            entries += (journal[other] ?? []).filter { entry in
                if !uncertainTime && abs(entry.occurredAt.timeIntervalSince(date)) <= 120 { return true }
                return entry.draft.accountID == account && entry.kind == kind
                    && bankMerchants[entry.id]?.contains(where: { Self.sameMerchant(merchant, bank: $0) }) == true
            }
            waiting += (pending[other] ?? []).filter { event in
                (!uncertainTime && abs(event.line.date.timeIntervalSince(date)) <= 120)
                    || (event.source == .bank && event.accountID == account
                        && Self.sameMerchant(merchant, bank: event.line.merchant))
            }
        }
        let matches = entries.filter { entry in
            let prior = entry.draft.accountID
            let incoming = entry.draft.destinationID
            if entry.kind == kind {
                if prior == account { return true }
                // A payment channel may have been named instead of the actual card.
                return uncertainTime || entry.legacyOrigins.contains(where: \.dateOnly)
                    || abs(entry.occurredAt.timeIntervalSince(date)) <= 120
                    || (row.merchant != nil && row.merchant == entry.merchantName)
            }
            switch kind {
            case .expense: return prior == account && [.transfer, .repayment, .loanOut].contains(entry.kind)
            case .income:
                return (prior == account && [.refund, .loanDraw, .collection].contains(entry.kind))
                    || (entry.kind == .transfer && incoming == account)
            case .transfer:
                return (entry.kind == .expense && prior == account) || (entry.kind == .income && prior == dest)
            default: return false
            }
        }
        item.candidates = matches.filter {
            $0.kind == kind && $0.draft.accountID == account && $0.draft.destinationID == dest
                && $0.historical == item.historical
        }.map(\.id)
        if case .link(let id) = choice {
            item.decision = item.candidates.contains(id) ? .link(id) : .review("所选流水已变化，请重新核对。")
            item.canSeparate = true
            return
        }
        let unresolved = waiting.contains { event in
            let flow = event.line.direction
            if kind == .expense && flow == .incoming { return false }
            if kind == .income && flow == .outgoing { return false }
            return event.accountID == nil || event.accountID == account || event.accountID == dest
                || abs(event.line.date.timeIntervalSince(date)) <= 120
        }
        let repeated = (inFile[key] ?? []).contains { other in
            if kind == other.row.kind {
                return (other.accountID == account || row.merchant != nil && other.row.merchant == row.merchant)
                    && (uncertainTime || other.row.dateOnly || abs(other.date.timeIntervalSince(date)) <= 120)
            }
            if kind == .transfer {
                return (other.row.kind == .expense && account == other.accountID)
                    || (other.row.kind == .income && dest == other.accountID)
            }
            return other.row.kind == .transfer
                && (kind == .income ? account == other.destinationID : account == other.accountID)
        }
        let reason: String?
        if reassigned {
            reason = "已有相同原始记录，但账户或补充时间不同，请确认是否为另一笔。"
        } else if !matches.isEmpty {
            reason = item.candidates.isEmpty ? "同额流水的账户或类型不同，请核对付款来源。" : "可能已在账本中，请核对并关联已有流水。"
        } else if unresolved {
            reason = "收件箱中有同额待处理凭证，请核对。"
        } else if repeated {
            reason = "本文件中有相似流水，请确认是否为另一笔。"
        } else {
            reason = nil
        }
        if let reason {
            item.canSeparate = true
            if choice != .separate { item.decision = .review(reason) }
        }
    }

    static func sameMerchant(_ label: String?, bank: String) -> Bool {
        guard let label = cleaned(label),
            let payee = cleaned(StatementSource.bankCounterparty(bank).merchant)
        else { return false }
        return LegacyCategoryMap.normalized(label) == LegacyCategoryMap.normalized(payee)
    }
}
