import Foundation

/// A scope is a filter over journal entries. A project and a category mean
/// their intersection. Scopes may overlap and their totals are never added.
struct BudgetScope: Equatable, Sendable {
    var category: LedgerCategory?
    var project: LedgerProject?

    var isTotal: Bool { category == nil && project == nil }
    static func preset(_ name: String) -> LedgerCategory {
        LedgerCategory(id: "preset.\(name)", path: name)
    }
    var title: String {
        if isTotal { return "总预算" }
        return [project?.name, category?.path].compactMap { $0 }.joined(separator: " · ")
    }

    func includes(_ entry: LedgerEntry) -> Bool {
        guard entry.expenseFen > 0 else { return false }
        if let project, entry.classification?.projectID != project.id { return false }
        guard let category else { return true }
        return entry.classification?.categoryID == category.id || entry.classification?.parentID == category.id
    }
}

struct BudgetDraft: Equatable, Sendable {
    let cycle: BudgetCycle
    let scope: BudgetScope
    let limitFen: Int64
}

struct SpendingBudget: Identifiable, Equatable, Sendable {
    let id: String
    let cycle: BudgetCycle
    let scope: BudgetScope
    /// Bound to the read date so a stale editor cannot change the next cycle.
    let period: BudgetPeriod
    let standardFen: Int64
    let temporaryFen: Int64?
    let revision: Int64

    var title: String { "\(cycle.title) · \(scope.title)" }
    var limitFen: Int64 { temporaryFen ?? standardFen }

}

struct BudgetProgress: Identifiable, Sendable {
    enum Status: Sendable { case upcoming, active, fast, reached, over, ended }

    let budget: SpendingBudget
    let period: BudgetPeriod
    let elapsed: Int
    let entries: [LedgerEntry]
    let spentFen: Int64
    let status: Status

    var id: String { budget.id }
    var title: String { budget.title }
    var scope: BudgetScope { budget.scope }
    var limitFen: Int64 { budget.limitFen }
    var remainingFen: Int64 { limitFen - spentFen }
    var fraction: Double { limitFen > 0 ? Double(spentFen) / Double(limitFen) : (spentFen > 0 ? 1 : 0) }
    var timeFraction: Double { Double(elapsed) / Double(period.days) }
    var isActive: Bool { status != .upcoming && status != .ended }
    var dailyFen: Int64 {
        guard isActive else { return 0 }
        return max(0, remainingFen) / Int64(period.days - elapsed + 1)
    }
    var warningText: String? {
        switch status {
        case .over: "已超出 \(Yuan.format(-remainingFen))"
        case .reached: limitFen == 0 ? "本期暂停新增支出" : "额度已用完"
        case .fast: "消费偏快，已用 \(percent(fraction))，时间已过 \(percent(timeFraction))"
        default: nil
        }
    }

    private func percent(_ ratio: Double) -> String {
        ratio.formatted(.percent.precision(.fractionLength(0)))
    }

    init(_ budget: SpendingBudget, entries: [LedgerEntry], today: String) throws {
        guard budget.standardFen > 0, budget.limitFen >= 0 else { throw BudgetError.invalidAmount }
        let span = budget.period
        let elapsed = try span.elapsed(on: today)
        let matches = entries.filter {
            span.start <= $0.businessDay && $0.businessDay <= min(today, span.end) && budget.scope.includes($0)
        }
        let spent = try matches.reduce(Int64(0)) { try sumFen($0, $1.expenseFen) }
        self.budget = budget
        period = span
        self.elapsed = elapsed
        self.entries = matches
        spentFen = spent
        if today < span.start {
            status = .upcoming
        } else if today > span.end {
            status = .ended
        } else if spent > budget.limitFen {
            status = .over
        } else if spent == budget.limitFen {
            status = .reached
        } else {
            // Require a ten-point lead over elapsed time. Compare integer
            // amounts so a one-fen boundary does not depend on rounding.
            let time = Int64(elapsed * 10 + span.days)
            let whole = Int64(span.days * 10)
            let threshold = try BudgetMath.scaled(budget.limitFen, by: min(time, whole), over: whole, roundUp: true)
            status = spent >= threshold ? .fast : .active
        }
    }
}

enum BudgetMath {
    /// Positive integer scaling, with an intermediate wide enough for cents
    /// multiplied by days or an income ratio. No floating-point currency.
    static func scaled(_ value: Int64, by numerator: Int64, over denominator: Int64, roundUp: Bool = false) throws
        -> Int64
    {
        guard value >= 0, numerator >= 0, denominator > 0 else { throw BudgetError.invalidAmount }
        let wide = UInt64(value).multipliedFullWidth(by: UInt64(numerator))
        guard wide.high < UInt64(denominator) else { throw SpendingPlan.Failure.amountOverflow }
        let parts = UInt64(denominator).dividingFullWidth(wide)
        guard let whole = Int64(exactly: parts.quotient) else { throw SpendingPlan.Failure.amountOverflow }
        return try sumFen(whole, roundUp && parts.remainder > 0 ? 1 : 0)
    }
}
