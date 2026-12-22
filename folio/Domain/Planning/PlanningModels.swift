import Foundation

struct PlanningSettings: Equatable, Sendable {
    var cadence: PlanningCadence = .rolling
    var emergencyFen: Int64 = 0
    var dailyFloorFen: Int64?
    var reserveFutureCredit = true
    var monthlyFloorFen: Int64?

    /// For a daily trial keep the higher amount on each day, including short months.
    func remainingLivingCost(in window: PlanningWindow, spentToday: Int64, atLeast dailyMinimum: Int64 = 0) throws
        -> Int64?
    {
        guard spentToday >= 0, dailyMinimum >= 0, (dailyFloorFen ?? 0) >= 0, (monthlyFloorFen ?? 0) >= 0,
            dailyFloorFen == nil || monthlyFloorFen == nil
        else { throw PlanningError.invalidAmount }
        if monthlyFloorFen == nil {
            guard dailyFloorFen != nil || dailyMinimum > 0 else { return nil }
            let dailyFloorFen = max(dailyMinimum, dailyFloorFen ?? 0)
            let (rest, overflow) = dailyFloorFen.multipliedReportingOverflow(by: Int64(window.days - 1))
            guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
            return try sumFen(rest, max(0, dailyFloorFen - spentToday))
        }
        guard let monthlyFloorFen else { return nil }
        // Split the remainder one fen at a time across the first days of the month.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard var date = CreditCycle.date(window.today, timeZone: .gmt) else { throw PlanningError.invalidDate }
        var total: Int64 = 0
        var left = window.days
        while left > 0 {
            let index = calendar.component(.day, from: date) - 1
            guard let count = calendar.range(of: .day, in: .month, for: date)?.count else {
                throw PlanningError.invalidDate
            }
            let days = min(count - index, left)
            let base = monthlyFloorFen / Int64(count)
            let daily = max(base, dailyMinimum)
            let remainder = daily > base ? 0 : Int(monthlyFloorFen % Int64(count))
            let extraDays = min(days, max(0, remainder - index))
            let (rest, overflow) = daily.multipliedReportingOverflow(by: Int64(days - 1))
            guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
            let first = daily + (extraDays > 0 ? 1 : 0)
            let spent = left == window.days ? min(spentToday, first) : 0
            total = try sumFen(total, rest, first - spent, Int64(max(0, extraDays - 1)))
            left -= days
            guard let next = calendar.date(byAdding: .day, value: days, to: date) else {
                throw PlanningError.invalidDate
            }
            date = next
        }
        return total
    }
}

struct PlannedBill: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let name: String
    let amountFen: Int64
    let dueOn: String
    let accountID: String?
    let monthlyDay: Int?
    let seriesID: String?
    let recurrence: PlanRecurrence

    init(
        id: String, name: String, amountFen: Int64, dueOn: String, accountID: String?,
        monthlyDay: Int?, seriesID: String?, recurrence: PlanRecurrence? = nil
    ) {
        self.id = id
        self.name = name
        self.amountFen = amountFen
        self.dueOn = dueOn
        self.accountID = accountID
        self.monthlyDay = monthlyDay
        self.seriesID = seriesID
        self.recurrence = recurrence ?? (monthlyDay == nil ? .once : .monthly)
    }
}

struct CreditDue: Identifiable, Sendable {
    let id: String
    let name: String
    let dueOn: String
    let payerID: String?
    var amountFen: Int64
    let estimated: Bool
    let creditID: String
    let statementID: String?
    var planID: String?
}

struct FundingGap: Identifiable, Sendable {
    let id: String
    let name: String
    let firstShortDay: String
    let amountFen: Int64
}

enum PlanningError: Error, Equatable {
    case invalidDate, invalidAmount, invalidBill, staleBill, unmatchedExpense, linkedExpense, insufficientBalance
    case missingSchedule, inconsistentDebt, unavailable, planChanged, duplicateRenewal
}
