import Foundation

enum FundingIntent: Sendable, Equatable {
    case balanced
    case save(Int64)
    case daily(Int64)
    case maximum
}

/// One finite budget. The suggested savings lines are pieces of savingsFen,
/// not a second list of amounts to deduct. Every value is in integer fen.
struct FundingPlan: Sendable, Equatable {
    let intent: FundingIntent
    let window: PlanningWindow
    let maximumFen: Int64?
    let savingsFen: Int64
    let savings: [SavingsBook.Suggestion]
    let unassignedFen: Int64
    let wishes: [WishAllocation.Line]
    let wishesFen: Int64
    let spendingFen: Int64
    let dailyFen: Int64
    let todayFen: Int64
    let weekFen: Int64
    let shortOfRequestFen: Int64
    let raisedToLivingFloor: Bool
    let paceFen: Int64?
    let cashGapFen: Int64
    let budgetGapFen: Int64
    let pendingCount: Int
    let strained: [FundingLocation]
    let needsLivingCost: Bool
    let estimated: Bool

    var weekDays: Int { min(7, window.days) }
    var canAllocate: Bool { maximumFen != nil && shortOfRequestFen == 0 }
    let reductionFen: Int64?

    init(_ intent: FundingIntent, basis: FundingBasis) throws {
        let forecast = basis.forecast
        let window = forecast.window
        let n = Int64(window.days)
        let week = min(n, 7)
        let available = max(0, forecast.discretionaryFen)
        let living = forecast.livingCostFen ?? 0
        let room = basis.roomFen
        let feasible = max(0, available - living)
        let pace = basis.pace.dailyFen

        var requestGap: Int64 = 0
        var raised = false
        var target: Int64 = 0
        var paceToKeep: Int64?
        switch intent {
        case .balanced:
            // Only a measured pace can reduce the amount considered for goals.
            // A recent slowdown is not extra money and cannot lower the living floor.
            if let pace {
                let cost = try basis.cost(perDay: pace, through: window.days)
                target = min(room ?? 0, max(0, available - cost))
                if room != nil, cost == available - target { paceToKeep = pace }
            } else {
                target = room ?? 0
            }
        case .save(let amount):
            guard amount > 0 else { throw PlanningError.invalidAmount }
            // May show hypothetical arithmetic without a living floor; the
            // preview stays non-actionable until the user confirms their floor.
            target = min(amount, feasible)
            requestGap = amount - target
        case .daily(let amount):
            guard amount > 0 else { throw PlanningError.invalidAmount }
            let requested = try Self.cost(perDay: amount, days: n, spentToday: basis.spentToday)
            let cost = try basis.cost(perDay: amount, through: window.days)
            raised = requested < cost
            requestGap = max(0, cost - available)
            target = min(feasible, max(0, available - cost))
            if requestGap == 0 { paceToKeep = amount }
        case .maximum:
            target = room ?? 0
        }

        let savings = basis.book.suggestions(in: basis.cashPlan, limitFen: room == nil ? 0 : target)
        let assigned = try savings.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
        var wishPlan: WishAllocation?
        if intent == .balanced {
            if target > assigned {
                wishPlan = WishAllocation(
                    wishes: basis.wishes, plan: basis.cashPlan, hasPending: basis.pendingCount > 0,
                    limitFen: target - assigned)
            }
            // Keep unassigned money flexible when there is too little history
            // to propose a realistic general savings amount.
            target = pace == nil ? assigned : target - (wishPlan?.totalFen ?? 0)
        }
        let forWishes = wishPlan?.totalFen ?? 0
        guard wishPlan?.releasing != true, target >= assigned, target <= feasible, forWishes <= feasible - target
        else { throw PlanningError.unavailable }
        let spending = available - target - forWishes
        let today: Int64
        let upcoming: Int64
        if let paceToKeep {
            today = max(basis.livingTodayFen, paceToKeep - basis.spentToday)
            upcoming = try basis.cost(perDay: paceToKeep, through: Int(week))
        } else if spending >= living {
            // Give each prefix its actual living costs, then split the flexible
            // amount. This handles today's prior spending and month boundaries.
            let flexible = spending - living
            let share = flexible / n
            today = try sumFen(basis.livingTodayFen, share)
            upcoming = week == n ? spending : try sumFen(basis.livingWeekFen, share * week)
        } else {
            today = spending / n
            upcoming = week == n ? spending : (spending / n) * week
        }
        guard today <= upcoming, upcoming <= spending else { throw PlanningError.unavailable }

        self.intent = intent
        self.window = window
        maximumFen = room
        self.savings = savings
        savingsFen = target
        unassignedFen = target - assigned
        wishes = wishPlan?.lines ?? []
        wishesFen = forWishes
        spendingFen = spending
        dailyFen = spending / n
        todayFen = today
        weekFen = upcoming
        shortOfRequestFen = requestGap
        raisedToLivingFloor = raised
        paceFen = pace
        reductionFen = try pace.map {
            let difference = max(0, try Self.cost(perDay: $0, days: n, spentToday: basis.spentToday) - spending)
            return difference / n + (difference % n == 0 ? 0 : 1)
        }
        cashGapFen = forecast.cashGapFen
        budgetGapFen = forecast.budgetGapFen
        pendingCount = basis.pendingCount
        strained = basis.locations.filter { $0.shortfallFen > 0 }
        needsLivingCost = forecast.livingCostFen == nil
        estimated = forecast.hasEstimates
    }

    private static func cost(perDay: Int64, days: Int64, spentToday: Int64) throws -> Int64 {
        let (rest, overflow) = perDay.multipliedReportingOverflow(by: days - 1)
        guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
        return try sumFen(rest, max(0, perDay - spentToday))
    }
}
