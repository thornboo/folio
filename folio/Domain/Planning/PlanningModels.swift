import Foundation

struct PlanningSettings: Equatable, Sendable {
    var cadence: PlanningCadence = .rolling
    var emergencyFen: Int64 = 0
    var dailyFloorFen: Int64?
    var reserveFutureCredit = true
    var monthlyFloorFen: Int64?

    func remainingLivingCost(in window: PlanningWindow, spentToday: Int64) throws -> Int64? {
        guard spentToday >= 0, (dailyFloorFen ?? 0) >= 0, (monthlyFloorFen ?? 0) >= 0,
            dailyFloorFen == nil || monthlyFloorFen == nil
        else { throw PlanningError.invalidAmount }
        if let dailyFloorFen {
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
            let daily = monthlyFloorFen / Int64(count)
            let remainder = Int(monthlyFloorFen % Int64(count))
            let extraDays = min(days, max(0, remainder - index))
            var part = daily * Int64(days) + Int64(extraDays)
            if left == window.days {
                part -= min(spentToday, daily + (extraDays > 0 ? 1 : 0))
            }
            total = try sumFen(total, part)
            left -= days
            guard let next = calendar.date(byAdding: .day, value: days, to: date) else {
                throw PlanningError.invalidDate
            }
            date = next
        }
        return total
    }
}

struct PlannedBill: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let amountFen: Int64
    let dueOn: String
    let accountID: String?
    let monthlyDay: Int?
    let seriesID: String?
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
}

struct FundingGap: Identifiable, Sendable {
    let id: String
    let name: String
    let firstShortDay: String
    let amountFen: Int64
}

enum PlanningError: Error, Equatable {
    case invalidDate, invalidAmount, invalidBill, staleBill, unmatchedExpense, linkedExpense, insufficientBalance
    case missingSchedule, inconsistentDebt, unavailable
}
