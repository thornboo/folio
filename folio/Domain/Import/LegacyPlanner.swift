import Foundation

/// Previews run on a value snapshot. The writer computes the same plan again
/// under the write lock, including the disposition of every original row.
enum LegacyPlanner {
    static func preview(
        _ document: LegacyExport, options: LegacyOptions = .init(), snapshot: LedgerSnapshot,
        now: Date = Date(), id: UUID = UUID()
    ) throws -> LegacyPreview {
        guard let cash = snapshot.cashFen, !snapshot.accounts.isEmpty else { throw LegacyMigrationError.missingAccount }
        let accounts = LegacyAccounts(snapshot, rows: document.rows, overrides: options.accounts)
        let categories = LegacyCategoryMap(snapshot: snapshot)
        var matching = LegacyMatches(snapshot: snapshot)
        var items = [LegacyItem]()
        var totals = LegacyTotals(skipped: document.skipped.count, cashBeforeFen: cash, cashAfterFen: cash)
        var balances = [String: LegacyBalance]()
        var validCategories = [LegacyCategoryKey: Set<String>]()
        var rowNumbers = Set(document.skipped.map(\.row))
        var targets = Set<String>()
        var capacity = accounts.capacity
        for row in document.rows {
            try Task.checkCancellation()
            guard rowNumbers.insert(row.row).inserted, row.row > 0, row.amountFen > 0,
                [.expense, .income, .transfer].contains(row.kind)
            else { throw LegacyMigrationError.invalid }
            let date = options.times[row.row] ?? row.date
            guard BusinessDay.local(date) == row.day else { throw LegacyMigrationError.invalid }
            let key = LegacyCategoryKey(row: row)
            let category: String?
            if let choice = options.categories[key] {
                if !choice.isEmpty {
                    if validCategories[key] == nil { validCategories[key] = Set(categories.choices(for: key)) }
                    guard validCategories[key]?.contains(choice) == true else { throw LegacyMigrationError.stale }
                }
                category = cleaned(choice)
            } else {
                category = categories.suggested(for: row)
            }
            let source = options.sourceOverrides[row.row] ?? accounts.resolved[row.account ?? ""]
            let destination =
                row.kind == .transfer
                ? options.destinationOverrides[row.row] ?? accounts.resolved[row.destination ?? ""] : nil
            let identity = matching.identify(
                row, provider: document.provider, source: source, destination: destination,
                corrected: options.times[row.row])
            let project = row.kind == .expense ? (row.project ?? (options.booksAsProjects ? row.book : nil)) : nil
            var item = LegacyItem(
                row: row, fingerprint: identity.fingerprint, sourceKey: identity.sourceKey,
                occurrence: identity.occurrence,
                date: date, accountID: source, destinationID: destination,
                category: category, project: project)
            let choice = options.choices[row.row]
            if choice == .skip {
                item.decision = .skip
            } else if let duplicate = identity.duplicate {
                item.decision = .duplicate(duplicate)
            } else if identity.conflict {
                item.decision = .review("原账单编号相同但内容有变化，请核对原文件。")
            } else if row.day > BusinessDay.local(now) || date > now {
                item.decision = .review("交易时间在未来。")
            } else if let reason = accounts.check(&item, knownTime: !row.dateOnly || options.times[row.row] != nil) {
                item.decision = .review(reason)
            } else if options.historyOnly && !item.historical {
                item.decision = .skip
            } else {
                matching.check(&item, choice: choice, reassigned: identity.reassigned)
                if case .link(let target) = item.decision, !targets.insert(target).inserted {
                    item.decision = .review("同一笔流水已被其他行选中。")
                }
            }
            if item.decision == .add, !item.historical, let account = item.accountID, let room = capacity[account] {
                if room < row.amountFen {
                    item.decision = .review("超出信用账户的可用额度，请核对金额和账户。")
                    item.canSeparate = false
                } else {
                    capacity[account] = room - row.amountFen
                }
            }
            switch item.decision {
            case .skip: totals.skipped += 1
            case .review: totals.pending += 1
            case .duplicate: totals.duplicates += 1
            case .link:
                totals.matched += 1
                matching.note(item)
            case .add:
                try accounts.include(item, in: &totals, balances: &balances)
                matching.note(item)
            }
            items.append(item)
        }
        return LegacyPreview(
            id: id, document: document, options: options, accounts: accounts.resolved, items: items, totals: totals,
            balances: balances.values.sorted { $0.id < $1.id })
    }
}

private struct LegacyAccounts {
    private struct Account: AccountOpening {
        let openingDay: String
        let openingThrough: Int64?
        let balance: LegacyBalance
    }
    private var index = [String: Account]()
    var resolved = [String: String]()
    var capacity = [String: Int64]()

    init(_ snapshot: LedgerSnapshot, rows: [LegacyRow], overrides: [String: String]) {
        for a in snapshot.accounts {
            index[a.id] = Account(
                openingDay: a.openingDay, openingThrough: a.openingThrough,
                balance: .init(id: a.id, name: a.name, credit: false, beforeFen: a.balanceFen, afterFen: a.balanceFen))
        }
        for a in snapshot.creditAccounts {
            let net = a.outstandingFen - a.creditBalanceFen
            index[a.id] = Account(
                openingDay: a.openingDay, openingThrough: a.openingThrough,
                balance: .init(id: a.id, name: a.name, credit: true, beforeFen: net, afterFen: net))
            capacity[a.id] = a.purchaseCapacityFen
        }
        let names = Dictionary(grouping: index.values) { LegacyCategoryMap.normalized($0.balance.name) }
        let targets = rows.filter { $0.kind == .transfer }.map { $0.destination ?? "" }
        let all = Set(rows.map { $0.account ?? "" } + targets)
        for label in all {
            if let id = overrides[label] {
                if index[id] != nil { resolved[label] = id }
            } else if !label.isEmpty, let matches = names[LegacyCategoryMap.normalized(label)], matches.count == 1 {
                resolved[label] = matches.first?.balance.id
            }
        }
    }

    func check(_ item: inout LegacyItem, knownTime: Bool) -> String? {
        guard let id = item.accountID, let source = index[id] else { return "请指定原账单对应的账户。" }
        if source.balance.credit && item.row.kind != .expense { return "收入和转账需要现金类账户。" }
        let day = item.row.day
        if !knownTime && source.openingDay == day && source.openingThrough != nil {
            return "开账当天只有日期，请补充实际时间。"
        }
        item.historical = source.includesInOpening(item.date)
        if item.row.kind == .transfer {
            guard let dest = item.destinationID, dest != id, let other = index[dest], !other.balance.credit
            else { return "转账需要两个不同的现金类账户。" }
            if !knownTime && other.openingDay == day && other.openingThrough != nil {
                return "转入账户开账当天只有日期，请补充实际时间。"
            }
            guard item.historical == other.includesInOpening(item.date) else {
                return "这笔转账只计入了一端的期初余额。请先核对两个账户，避免重复增减。"
            }
        }
        return nil
    }

    func include(_ item: LegacyItem, in totals: inout LegacyTotals, balances: inout [String: LegacyBalance]) throws {
        let amount = item.row.amountFen
        guard let id = item.accountID, let source = index[id] else { throw LegacyMigrationError.invalid }
        totals.added += 1
        if item.historical { totals.historical += 1 }
        switch item.row.kind {
        case .expense: totals.expenseFen = try sumFen(totals.expenseFen, amount)
        case .income: totals.incomeFen = try sumFen(totals.incomeFen, amount)
        case .transfer: totals.transferFen = try sumFen(totals.transferFen, amount)
        default: throw LegacyMigrationError.invalid
        }
        let delta = item.row.kind == .income || source.balance.credit ? amount : -amount
        var from = balances[id] ?? source.balance
        if !item.historical { from.afterFen = try legacySum(from.afterFen, delta) }
        balances[id] = from
        if let other = item.destinationID, let target = index[other] {
            var to = balances[other] ?? target.balance
            if !item.historical { to.afterFen = try legacySum(to.afterFen, amount) }
            balances[other] = to
        } else if !item.historical && !source.balance.credit {
            totals.cashAfterFen = try legacySum(totals.cashAfterFen, delta)
        }
    }
}

private func legacySum(_ balance: Int64, _ movement: Int64) throws -> Int64 {
    let (sum, overflow) = balance.addingReportingOverflow(movement)
    guard !overflow else { throw LedgerError.invalidAmount }
    return sum
}
