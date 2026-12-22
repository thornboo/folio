import Foundation

/// Every proposal belongs to one budget, one current period and one read
/// of the facts that justified the change. An adjustment never moves funds.
struct BudgetChange: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let today: String
    let revision: Int64
    let spentFen: Int64
    let currentFen: Int64
    let proposedFen: Int64
    let reason: String
}

struct BudgetReview: Sendable {
    let items: [BudgetProgress]
    let active: [BudgetProgress]
    let alerts: [BudgetProgress]
    let history: BudgetHistory?
    let suggestions: [BudgetSuggestion]
    let adjustments: [BudgetChange]

    init(snapshot: LedgerSnapshot, outlook: CashOutlook? = nil) throws {
        let today = snapshot.plan.window.today
        let progress = try snapshot.budgets.map { try BudgetProgress($0, entries: snapshot.entries, today: today) }
        items = progress
        let live = progress.filter(\.isActive)
        active = live
        alerts = live.filter { $0.spentFen > 0 && $0.warningText != nil }.sorted { $0.fraction > $1.fraction }
        let history = try? BudgetHistory(snapshot: snapshot)
        self.history = history
        suggestions = history?.monthlySuggestions(snapshot) ?? []
        guard !live.isEmpty, snapshot.imports.pending.isEmpty, snapshot.plan.issue == nil,
            let projection = snapshot.plan.projection, snapshot.plan.cashFen == snapshot.cashFen
        else {
            adjustments = []
            return
        }
        let forecast = outlook ?? (try? CashOutlook(snapshot: snapshot))
        adjustments = live.compactMap { progress in
            try? Self.adjustment(
                for: progress, plan: snapshot.plan, projection: projection, history: history, outlook: forecast)
        }
    }

    private static func adjustment(
        for item: BudgetProgress, plan: CashPlan, projection: SpendingPlan.Projection,
        history: BudgetHistory?, outlook: CashOutlook?
    ) throws -> BudgetChange? {
        guard item.remainingFen > 0, item.budget.temporaryFen == nil else { return nil }
        let left = item.period.days - item.elapsed + 1
        let days = min(left, plan.window.days)
        guard let window = PlanningWindow(today: plan.window.today, cadence: .rolling, rollingDays: days)
        else { throw BudgetError.invalidPeriod }
        // Compare only the part before the next payday or budget boundary.
        // Keep later days untouched instead of assuming any future wage.
        let covered = try BudgetMath.scaled(item.remainingFen, by: Int64(days), over: Int64(left), roundUp: true)
        let essential = try essentialSpending(item.scope, plan: plan, window: window)
        let adjustable = max(0, covered - essential)
        guard adjustable > 0 else { return nil }
        let room = projection.availableToAllocateFen ?? max(0, projection.discretionaryFen)
        var limit = min(room, adjustable)
        var reasons: [String] = []
        if limit < adjustable {
            let commitments = try sumFen(plan.fixedPaymentsFen, projection.dueFen)
            reasons.append("本期账单与还款 \(Yuan.format(commitments))，按已到账资金可灵活安排 \(Yuan.format(room))")
        }
        // The outlook already starts from posted cash and releases each debt
        // reserve on payment. A negative low leaves no extra room to spend.
        if let outlook, limit > 0,
            let low = outlook.timeline.filter({ $0.id >= plan.window.endExclusive }).min(by: {
                $0.lowBudgetFen < $1.lowBudgetFen
            }),
            low.lowBudgetFen < limit
        {
            limit = max(0, low.lowBudgetFen)
            let pressure = outlook.pressureHigh ? "，还款压力较大" : ""
            let balance = low.lowBudgetFen < 0 ? "预计还差 \(Yuan.format(-low.lowBudgetFen))" : "预计仅余 \(Yuan.format(limit))"
            reasons.append("按后续收支和预留，\(low.id) \(balance)\(pressure)")
        }
        // Use two complete, adjacent windows of actual income. Include no
        // loans, transfers, payroll estimates or receipts before opening.
        // A 30-day window can fall between two monthly paydays. Missing
        // receipts alone must not be interpreted as losing all income.
        if let history, history.coversIncomeComparison, history.income[0] > 0, history.income[1] > 0 {
            let recent = history.income[0]
            let prior = history.income[1]
            let threshold = try BudgetMath.scaled(prior, by: 9, over: 10)
            if recent <= threshold {
                let matched = try BudgetMath.scaled(adjustable, by: recent, over: prior)
                if matched < limit {
                    limit = matched
                    reasons.append("近 30 天已记收入 \(Yuan.format(recent))，前 30 天为 \(Yuan.format(prior))")
                }
            }
        }
        guard limit < adjustable else { return nil }
        let proposed = item.limitFen - (adjustable - limit)
        if essential > 0 { reasons.append("本次保留计划内支出 \(Yuan.format(essential))") }
        if days < left { reasons.append("只调整含今天的 \(days) 天，后续 \(left - days) 天的额度不变") }
        if plan.livingCostFen == nil { reasons.append("尚未设置生活费") }
        return BudgetChange(
            id: item.id, title: item.title, today: plan.window.today, revision: item.budget.revision,
            spentFen: item.spentFen, currentFen: item.limitFen, proposedFen: proposed,
            reason: reasons.joined(separator: "。") + "。")
    }

    /// Scheduled purchases and the living floor are already protected in
    /// cash planning. Do not mistake them for a second flexible allowance.
    private static func essentialSpending(_ scope: BudgetScope, plan: CashPlan, window: PlanningWindow) throws -> Int64
    {
        let includesLiving =
            scope.isTotal
            || (scope.project == nil
                && ["餐饮", "交通"].contains(scope.category?.path ?? ""))
        let living =
            includesLiving
            ? try plan.settings.remainingLivingCost(in: window, spentToday: plan.spentToday) ?? 0 : 0
        guard scope.isTotal else { return living }
        let bills = try plan.dueBills.filter { $0.dueOn < window.endExclusive }.reduce(Int64(0)) {
            try sumFen($0, $1.amountFen)
        }
        return try sumFen(living, bills, plan.dueCharges(before: window.endExclusive))
    }
}
