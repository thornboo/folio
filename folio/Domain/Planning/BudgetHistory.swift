import Foundation

struct BudgetSuggestion: Identifiable, Sendable {
    let draft: BudgetDraft
    let reason: String
    var id: String { (draft.scope.category?.id ?? "") + ":" + (draft.scope.project?.id ?? "") }
    var title: String { "\(draft.cycle.title) · \(draft.scope.title)" }
    var amountFen: Int64 { draft.limitFen }
}

/// Adjacent 30-day blocks, newest first. Each expense contributes once,
/// weighted 3:2:1 by recency. Today is still incomplete.
struct BudgetHistory: Sendable {
    private struct Sample: Sendable {
        var blocks: [Int64] = [0, 0, 0]
        var dates = Set<String>()

        mutating func add(_ amount: Int64, on day: String, block: Int) throws {
            guard amount > 0 else { return }
            blocks[block] = try sumFen(blocks[block], amount)
            dates.insert(day)
        }

        func amount(for days: Int, observed: Int) throws -> Int64? {
            guard observed >= 7, dates.count >= 3 else { return nil }
            var weighted: Int64 = 0
            var count: Int64 = 0
            for index in blocks.indices {
                let weight = Int64(3 - index)
                let covered = max(0, min(30, observed - 30 * index))
                count += Int64(covered) * weight
                weighted = try sumFen(weighted, BudgetMath.scaled(blocks[index], by: weight, over: 1))
            }
            let result = try BudgetMath.scaled(weighted, by: Int64(days), over: count, roundUp: true)
            return result > 0 ? result : nil
        }
    }

    private let today: String
    private let total: Sample
    private let categories: [String: Sample]
    private let projects: [String: Sample]
    private let rows: [(entry: LedgerEntry, block: Int)]
    private let observedDays: Int
    let coversIncomeComparison: Bool
    let income: [Int64]

    init(snapshot: LedgerSnapshot) throws {
        today = snapshot.plan.window.today
        guard let end = CreditCycle.date(today, timeZone: .gmt) else { throw BudgetError.invalidPeriod }
        var ages: [String: Int] = [:]
        for age in 1...90 {
            ages[try BudgetPeriod.offset(end, -age)] = age
        }
        var all = Sample()
        var categories: [String: Sample] = [:]
        var projects: [String: Sample] = [:]
        var rows: [(LedgerEntry, Int)] = []
        var income: [Int64] = [0, 0]
        var oldest: String?
        var covered = false
        for entry in snapshot.entries where !entry.isReversed && entry.businessDay < today {
            if entry.incomeFen > 0 || entry.expenseFen > 0 {
                oldest = min(oldest ?? entry.businessDay, entry.businessDay)
                if !entry.historical && (ages[entry.businessDay] ?? 90) >= 60 { covered = true }
            }
            guard let age = ages[entry.businessDay] else { continue }
            let block = (age - 1) / 30
            if block < 2 && entry.kind == .income && !entry.historical {
                income[block] = try sumFen(income[block], entry.incomeFen)
            }
            guard entry.expenseFen > 0 else { continue }
            try all.add(entry.expenseFen, on: entry.businessDay, block: block)
            rows.append((entry, block))
            for part in entry.expensePortions {
                for id in Set([part.categoryID, part.parentID].compactMap({ $0 })) {
                    try categories[id, default: Sample()].add(part.amountFen, on: entry.businessDay, block: block)
                }
                if let id = part.projectID {
                    try projects[id, default: Sample()].add(part.amountFen, on: entry.businessDay, block: block)
                }
            }
        }
        self.total = all
        self.categories = categories
        self.projects = projects
        self.income = income
        coversIncomeComparison = covered
        self.rows = rows
        observedDays = oldest.map { ages[$0] ?? 90 } ?? 0
    }

    func suggestion(for scope: BudgetScope, cycle: BudgetCycle) throws -> BudgetSuggestion? {
        let sample: Sample?
        switch (scope.category, scope.project) {
        case (nil, nil): sample = total
        case (let category?, nil): sample = categories[category.id]
        case (nil, let project?): sample = projects[project.id]
        case (.some, .some):
            var combined = Sample()
            for row in rows {
                try combined.add(scope.amount(in: row.entry), on: row.entry.businessDay, block: row.block)
            }
            sample = combined
        }
        let span = try cycle.period(on: today)
        guard let sample, let amount = try sample.amount(for: span.days, observed: observedDays) else { return nil }
        let recent = sample.blocks[0]
        let two = try sumFen(recent, sample.blocks[1])
        var totals = ["近 \(min(30, observedDays)) 天 \(Yuan.format(recent))"]
        if observedDays > 30 { totals.append("近 \(min(60, observedDays)) 天 \(Yuan.format(two))") }
        if observedDays > 60 {
            totals.append("近 \(observedDays) 天 \(Yuan.format(try sumFen(two, sample.blocks[2])))")
        }
        let reason = totals.joined(separator: "，") + "。按近期消费加权估算 \(span.days) 天。"
        return BudgetSuggestion(draft: .init(cycle: cycle, scope: scope, limitFen: amount), reason: reason)
    }

    func monthlySuggestions(_ snapshot: LedgerSnapshot) -> [BudgetSuggestion] {
        let existing = snapshot.budgets.filter { $0.cycle == .monthly }.map(\.scope)
        var scopes = [BudgetScope()]
        scopes += snapshot.expenseCategories.map { BudgetScope(category: $0) }
        scopes += snapshot.projects.map { BudgetScope(project: $0) }
        let results = scopes.filter { !existing.contains($0) }.compactMap { try? suggestion(for: $0, cycle: .monthly) }
        return Array(results.sorted { $0.amountFen > $1.amountFen }.prefix(6))
    }
}
