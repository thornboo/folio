import Foundation

/// A read-only scenario. Start from posted, unfrozen cash, never from a
/// discretionary figure that already deducts some of these same payments.
struct CashOutlook: Sendable {
    static let horizons = [30, 60, 90]

    struct Event: Identifiable, Sendable {
        enum Kind: Sendable { case regularIncome, variableIncome, bill, repayment }
        let id: String
        let name: String
        let dueOn: String
        let accountID: String?
        let kind: Kind
        let amountFen: Int64
        var estimated = false
        var isReceipt: Bool { kind == .regularIncome || kind == .variableIncome }
    }

    struct Day: Identifiable, Sendable {
        let id: String
        let events: [Event]
        let livingFen: Int64
        let lowCashFen: Int64
        let lowBudgetFen: Int64
        let closingFen: Int64
    }

    struct Period: Identifiable, Sendable {
        let id: String
        var end: String
        var regularFen: Int64 = 0
        var variableFen: Int64 = 0
        var billsFen: Int64 = 0
        var repaymentsFen: Int64 = 0
        var livingFen: Int64 = 0
        var closingFen: Int64 = 0
        var remainingFen: Int64 = 0
    }

    let days: Int
    let endOn: String
    let openingCashFen: Int64
    let regularIncomeFen: Int64
    /// Includes eligible variable receipts even when the scenario excludes them.
    let variableIncomeFen: Int64
    let totalIncomeFen: Int64
    let firstGapWithoutReceipts: String?
    let closingWithoutReceiptsFen: Int64
    let billsFen: Int64
    let repaymentsFen: Int64
    let livingCostFen: Int64?
    let closingCashFen: Int64
    let protectedFen: Int64
    let remainingFen: Int64
    let firstCashGapDay: String?
    let cashGapFen: Int64
    let firstBudgetGapDay: String?
    let budgetGapFen: Int64
    let payerGaps: [FundingGap]
    let unconfirmedIncomeCount: Int
    let repaymentRatio: Int?
    let pressureHigh: Bool
    let periods: [Period]
    let timeline: [Day]
    private let peak: Period?
    var peakStart: String? { peak?.id }
    var peakEnd: String? { peak?.end }
    var peakRepaymentFen: Int64 { peak?.repaymentsFen ?? 0 }
    private(set) var guidance: [String] = []

    init(snapshot: LedgerSnapshot, days: Int = 90, includeVariable: Bool = false) throws {
        let plan = snapshot.plan
        guard Self.horizons.contains(days), !snapshot.accounts.isEmpty, plan.issue == nil,
            let cash = snapshot.cashFen, plan.cashFen == cash, plan.projection != nil,
            let window = PlanningWindow(today: plan.window.today, cadence: .rolling, rollingDays: days)
        else { throw PlanningError.unavailable }

        let expected = snapshot.plannedIncomes.filter { $0.dueOn < window.endExclusive }
        let eligible = expected.filter { !$0.needsReview(on: window.today) }
        unconfirmedIncomeCount = expected.count - eligible.count
        variableIncomeFen = try eligible.filter(\.isVariable).reduce(0) { try sumFen($0, $1.amountFen) }
        let receipts = eligible.filter { includeVariable || !$0.isVariable }
        let events = Self.events(plan: plan, window: window, receipts: receipts)
        let result = try Self.project(
            plan: plan, window: window, opening: cash, accounts: snapshot.accounts, events: events)
        let periods = result.periods
        let timeline = result.timeline
        guard let last = periods.last else { throw PlanningError.unavailable }
        self.days = days
        self.periods = periods
        self.timeline = timeline
        endOn = last.end
        openingCashFen = cash
        regularIncomeFen = try periods.reduce(0) { try sumFen($0, $1.regularFen) }
        totalIncomeFen = try sumFen(regularIncomeFen, includeVariable ? variableIncomeFen : 0)
        firstGapWithoutReceipts = result.firstGapWithoutReceipts
        closingWithoutReceiptsFen = try Self.adjusted(last.closingFen, by: -totalIncomeFen)
        billsFen = try periods.reduce(0) { try sumFen($0, $1.billsFen) }
        repaymentsFen = try periods.reduce(0) { try sumFen($0, $1.repaymentsFen) }
        livingCostFen = plan.livingCostFen == nil ? nil : try periods.reduce(0) { try sumFen($0, $1.livingFen) }
        closingCashFen = last.closingFen
        protectedFen = result.protected
        remainingFen = last.remainingFen
        firstCashGapDay = timeline.first { $0.lowCashFen < 0 }?.id
        cashGapFen = max(0, -(timeline.map(\.lowCashFen).min() ?? 0))
        firstBudgetGapDay = timeline.first { $0.lowBudgetFen < 0 }?.id
        budgetGapFen = max(0, -(timeline.map(\.lowBudgetFen).min() ?? 0))
        payerGaps = result.gaps
        peak = periods.filter { $0.repaymentsFen > 0 }.max { $0.repaymentsFen < $1.repaymentsFen }
        repaymentRatio = Self.percentage(repaymentsFen, of: regularIncomeFen)
        pressureHigh = result.repaymentShortfall || (regularIncomeFen > 0 && repaymentsFen > regularIncomeFen)
        guidance = suggestions(for: snapshot)
    }

    private static func events(plan: CashPlan, window: PlanningWindow, receipts: [PlannedIncome]) -> [String: [Event]] {
        var items: [Event] = []
        for bill in plan.outlookBills where bill.dueOn < window.endExclusive {
            items.append(
                .init(
                    id: "bill.\(bill.id)", name: bill.name, dueOn: bill.dueOn, accountID: bill.accountID,
                    kind: .bill, amountFen: bill.amountFen))
        }
        for debt in plan.payments where debt.dueOn < window.endExclusive {
            items.append(
                .init(
                    id: "debt.\(debt.id)", name: debt.name, dueOn: debt.dueOn, accountID: debt.payerID,
                    kind: .repayment, amountFen: debt.amountFen, estimated: debt.estimated))
        }
        for receipt in receipts {
            items.append(
                .init(
                    id: "receipt.\(receipt.id)", name: receipt.name, dueOn: receipt.dueOn, accountID: receipt.accountID,
                    kind: receipt.isVariable ? .variableIncome : .regularIncome, amountFen: receipt.amountFen))
        }
        // Overdue bills need cash today. Late or ambiguous receipts never offset them.
        return Dictionary(grouping: items) { max(window.today, $0.dueOn) }
    }

    /// Percentages are for display only. Pressure comparisons use exact fen.
    private static func percentage(_ part: Int64, of whole: Int64) -> Int? {
        guard whole > 0 else { return nil }
        return Int(exactly: (Double(part) * 100 / Double(whole)).rounded())
    }
}

extension CashOutlook {
    private struct Projection {
        var timeline: [Day] = []
        var periods: [Period] = []
        var protected: Int64
        var gaps: [FundingGap] = []
        var repaymentShortfall = false
        var firstGapWithoutReceipts: String?
    }

    private struct Payer {
        let name: String
        var cash: Int64
        var firstGap: String?
        var gapFen: Int64 = 0

        mutating func apply(_ event: Event, day: String) throws {
            cash = try CashOutlook.adjusted(cash, by: event.isReceipt ? event.amountFen : -event.amountFen)
            if !event.isReceipt && cash < 0 {
                firstGap = firstGap ?? day
                gapFen = max(gapFen, -cash)
            }
        }
    }

    /// Bills, repayments and today's remaining living costs precede receipts
    /// on each day. Keep the low point even when the evening balance recovers.
    private static func project(
        plan: CashPlan, window: PlanningWindow, opening: Int64, accounts: [LedgerAccount], events: [String: [Event]]
    ) throws -> Projection {
        let reserves = try plan.outlookReserves()
        var result = Projection(protected: reserves.initial)
        var balances: [String: Payer] = [:]
        for account in accounts {
            guard account.heldFen >= 0 else { throw PlanningError.invalidAmount }
            let available = try adjusted(account.balanceFen, by: -account.heldFen)
            balances[account.id] = Payer(name: account.name, cash: available)
        }
        var cash = opening
        var received: Int64 = 0
        var day = window.today
        var period = Period(id: day, end: day)
        for index in 0..<window.days {
            guard let single = PlanningWindow(today: day, cadence: .rolling, rollingDays: 1) else {
                throw PlanningError.invalidDate
            }
            let living =
                try plan.settings.remainingLivingCost(
                    in: single, spentToday: index == 0 ? plan.spentToday : 0) ?? 0
            period.livingFen = try sumFen(period.livingFen, living)
            var outflow = living
            var deposits: Int64 = 0
            var hasRepayment = false
            let items = events[day] ?? []
            for item in items {
                guard item.amountFen > 0 else { throw PlanningError.invalidAmount }
                if item.isReceipt {
                    deposits = try sumFen(deposits, item.amountFen)
                } else {
                    outflow = try sumFen(outflow, item.amountFen)
                }
                if let payer = item.accountID {
                    try balances[payer]?.apply(item, day: day)
                    if item.kind == .repayment, let balance = balances[payer], balance.cash < 0 {
                        result.repaymentShortfall = true
                    }
                }
                switch item.kind {
                case .bill: period.billsFen = try sumFen(period.billsFen, item.amountFen)
                case .repayment:
                    hasRepayment = true
                    period.repaymentsFen = try sumFen(period.repaymentsFen, item.amountFen)
                case .regularIncome: period.regularFen = try sumFen(period.regularFen, item.amountFen)
                case .variableIncome: period.variableFen = try sumFen(period.variableFen, item.amountFen)
                }
            }
            let release = reserves.releases[day] ?? 0
            guard release <= result.protected else { throw PlanningError.inconsistentDebt }
            result.protected -= release
            let lowCash = try adjusted(cash, by: -outflow)
            if lowCash < received, result.firstGapWithoutReceipts == nil {
                result.firstGapWithoutReceipts = day
            }
            received = try sumFen(received, deposits)
            let lowBudget = try adjusted(lowCash, by: -result.protected)
            if hasRepayment && lowBudget < 0 { result.repaymentShortfall = true }
            cash = try adjusted(lowCash, by: deposits)
            result.timeline.append(
                .init(
                    id: day, events: items, livingFen: living, lowCashFen: lowCash, lowBudgetFen: lowBudget,
                    closingFen: cash))
            if (index + 1).isMultiple(of: 30) {
                period.end = day
                period.closingFen = cash
                period.remainingFen = try adjusted(cash, by: -result.protected)
                result.periods.append(period)
                period = Period(id: single.endExclusive, end: single.endExclusive)
            }
            day = single.endExclusive
        }
        for (id, payer) in balances {
            if let date = payer.firstGap {
                result.gaps.append(.init(id: id, name: payer.name, firstShortDay: date, amountFen: payer.gapFen))
            }
        }
        result.gaps.sort { ($0.firstShortDay, $0.id) < ($1.firstShortDay, $1.id) }
        return result
    }

    /// A negative balance is valid, but its absolute shortfall must also fit in fen.
    private static func adjusted(_ balance: Int64, by delta: Int64) throws -> Int64 {
        let (next, overflow) = balance.addingReportingOverflow(delta)
        guard !overflow, next != .min else { throw SpendingPlan.Failure.amountOverflow }
        return next
    }
}
