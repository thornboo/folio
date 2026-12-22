import Foundation

/// Reconcile dated outflows with the same projection that powers the home balance.
/// Future income is never assumed. An account warning is not another outflow.
struct CashForecast: Sendable {
    struct Item: Identifiable, Sendable {
        enum Kind: Sendable { case bill, repayment, purchase }
        let id: String
        let kind: Kind
        let name: String
        let dueOn: String
        let amountFen: Int64
        let estimated: Bool
    }

    struct Day: Identifiable, Sendable {
        let day: String
        let items: [Item]
        let dueFen: Int64
        let balanceFen: Int64

        var id: String { day }
        var hasEstimates: Bool { items.contains(where: \.estimated) }
    }

    let window: PlanningWindow
    let openingCashFen: Int64
    let days: [Day]
    let finalCashFen: Int64
    let protectedFen: Int64
    let discretionaryFen: Int64
    let livingCostFen: Int64?
    let remainingFen: Int64
    let firstCashGapDay: String?
    let firstBudgetGapDay: String?

    var cashGapFen: Int64 { max(0, -finalCashFen) }
    var budgetGapFen: Int64 { max(0, -remainingFen) }
    var committedFen: Int64 { openingCashFen - finalCashFen }
    var dailyFen: Int64 { max(0, discretionaryFen) / Int64(window.days) }
    var hasEstimates: Bool { days.contains(where: \.hasEstimates) }

    init(plan: CashPlan, trial: CashPlan.Trial? = nil) throws {
        guard let baseline = plan.projection, let start = trial?.cashFen ?? plan.cashFen else {
            throw plan.issue ?? PlanningError.unavailable
        }
        let result = trial?.projection ?? baseline
        window = plan.window
        openingCashFen = start
        finalCashFen = result.projectedCashFen
        discretionaryFen = result.discretionaryFen
        protectedFen = try Self.difference(finalCashFen, discretionaryFen)
        livingCostFen = trial?.livingCostFen ?? plan.livingCostFen
        remainingFen = try Self.difference(discretionaryFen, livingCostFen ?? 0)
        guard remainingFen != .min else { throw SpendingPlan.Failure.amountOverflow }

        let events = try Self.schedule(plan, trial: trial)
        let grouped = Dictionary(grouping: events) { max(plan.window.today, $0.dueOn) }
        var balance = start
        var dates: [Day] = []
        for date in grouped.keys.sorted() {
            let items = (grouped[date] ?? []).sorted { ($0.dueOn, $0.id) < ($1.dueOn, $1.id) }
            let due = try items.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
            balance = try Self.difference(balance, due)
            dates.append(Day(day: date, items: items, dueFen: due, balanceFen: balance))
        }
        // Never invent a due date to fill a missing installment or present a misleading safe balance.
        guard balance == finalCashFen else { throw PlanningError.inconsistentDebt }
        days = dates
        firstCashGapDay = start < 0 ? window.today : dates.first { $0.balanceFen < 0 }?.day
        firstBudgetGapDay =
            remainingFen < 0
            ? try Self.firstShortDay(
                plan, days: dates, opening: start, protected: protectedFen,
                alreadySpent: trial?.spentToday ?? plan.spentToday)
            : nil
    }

    private static func schedule(_ plan: CashPlan, trial: CashPlan.Trial?) throws -> [Item] {
        var items: [Item] = []
        for bill in plan.bills {
            guard CreditCycle.date(bill.dueOn, timeZone: .gmt) != nil else { throw PlanningError.invalidDate }
            if bill.dueOn < plan.window.endExclusive {
                items.append(
                    Item(
                        id: "bill.\(bill.id).\(bill.dueOn)", kind: .bill, name: bill.name, dueOn: bill.dueOn,
                        amountFen: bill.amountFen, estimated: false))
            }
        }
        for debt in plan.payments {
            guard CreditCycle.date(debt.dueOn, timeZone: .gmt) != nil else { throw PlanningError.missingSchedule }
            if debt.dueOn < plan.window.endExclusive {
                items.append(
                    Item(
                        id: "credit.\(debt.id)", kind: .repayment, name: debt.name, dueOn: debt.dueOn,
                        amountFen: debt.amountFen, estimated: debt.estimated))
            }
        }
        if let trial, let day = trial.dueOn, plan.window.includes(day) {
            items.append(
                Item(
                    id: "trial", kind: .purchase, name: trial.creditName ?? "本次购买",
                    dueOn: day, amountFen: trial.paymentFen, estimated: true))
        }
        return items
    }

    /// Check the inclusive prefix through each candidate day. Every change is an outflow,
    /// so even a far-away one-off payday needs only logarithmically many checkpoints.
    private static func firstShortDay(
        _ plan: CashPlan, days: [Day], opening: Int64, protected: Int64, alreadySpent: Int64
    ) throws -> String {
        let window = plan.window
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(window.today, timeZone: .gmt) else { throw PlanningError.invalidDate }
        func date(_ offset: Int) throws -> String {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else {
                throw PlanningError.invalidDate
            }
            return BusinessDay.local(day, timeZone: .gmt)
        }
        var low = 0
        var high = window.days - 1
        while low < high {
            let mid = low + (high - low) / 2
            let end = try date(mid + 1)
            let balance = days.last { $0.day < end }?.balanceFen ?? opening
            guard let prefix = PlanningWindow(today: window.today, cadence: .once(end)) else {
                throw PlanningError.invalidDate
            }
            let living = try plan.settings.remainingLivingCost(in: prefix, spentToday: alreadySpent) ?? 0
            if try difference(balance, protected) < living {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return try date(low)
    }

    private static func difference(_ amount: Int64, _ deduction: Int64) throws -> Int64 {
        let (value, overflow) = amount.subtractingReportingOverflow(deduction)
        guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
        return value
    }
}
