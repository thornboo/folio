/// A point-in-time projection. Neither displaying it nor trying a purchase touches the journal.
struct CashPlan: Sendable {
    let window: PlanningWindow
    let settings: PlanningSettings
    let bills: [PlannedBill]
    let payments: [CreditDue]
    let gaps: [FundingGap]
    let projection: SpendingPlan.Projection?
    let issue: PlanningError?
    private let inputs: SpendingPlan
    private let accounts: [LedgerAccount]

    var fixedPaymentsFen: Int64 { inputs.fixedPaymentsFen }
    var wishesFen: Int64 { inputs.wishesFen }
    var livingCostFen: Int64? { inputs.remainingLivingCostFen }
    var dailyFen: Int64? { projection.map { max(0, $0.discretionaryFen) / Int64(window.days) } }
    var dueBills: [PlannedBill] { bills.filter { window.includes($0.dueOn) } }
    var hasEstimates: Bool { payments.contains { $0.estimated && window.includes($0.dueOn) } }

    init(
        window: PlanningWindow, settings: PlanningSettings, cashFen: Int64?,
        accounts: [LedgerAccount] = [], bills: [PlannedBill] = [], payments: [CreditDue] = [],
        debts: [SpendingPlan.Debt] = [], wishesFen: Int64 = 0, spentToday: Int64 = 0,
        issue: PlanningError? = nil
    ) {
        self.window = window
        self.settings = settings
        self.accounts = accounts
        self.bills = bills
        self.payments = payments
        var input = SpendingPlan(
            cashFen: cashFen, fixedPaymentsFen: 0, debts: debts,
            emergencyFen: settings.emergencyFen, wishesFen: wishesFen)
        var gaps: [FundingGap] = []
        var problem = issue
        var result: SpendingPlan.Projection?
        do {
            let current = bills.filter { window.includes($0.dueOn) }
            input.fixedPaymentsFen = try current.reduce(0) { try sumFen($0, $1.amountFen) }
            input.remainingLivingCostFen = try settings.remainingLivingCost(in: window, spentToday: spentToday)
            gaps = try Self.fundingGaps(
                accounts: accounts, bills: current, payments: payments.filter { window.includes($0.dueOn) })
            if problem == nil, cashFen != nil { result = try input.project() }
        } catch {
            // A bad or unrepresentable projection must not lock the user out of their ledger.
            problem = .unavailable
        }
        self.gaps = gaps
        self.inputs = input
        self.projection = result
        self.issue = problem
    }

    /// A payer shortfall is a warning, not another deduction from combined cash.
    private static func fundingGaps(accounts: [LedgerAccount], bills: [PlannedBill], payments: [CreditDue]) throws
        -> [FundingGap]
    {
        var dates: [String: [(String, Int64)]] = [:]
        for bill in bills {
            if let id = bill.accountID { dates[id, default: []].append((bill.dueOn, bill.amountFen)) }
        }
        for payment in payments {
            if let id = payment.payerID { dates[id, default: []].append((payment.dueOn, payment.amountFen)) }
        }
        var result: [FundingGap] = []
        for account in accounts {
            guard let assigned = dates[account.id] else { continue }
            let (usable, underflow) = account.balanceFen.subtractingReportingOverflow(account.heldFen)
            guard !underflow else { throw SpendingPlan.Failure.amountOverflow }
            var required: Int64 = 0
            var first: String?
            for (day, amount) in assigned.sorted(by: { $0.0 < $1.0 }) {
                required = try sumFen(required, amount)
                if first == nil && required > usable { first = day }
            }
            if let first {
                let (shortfall, overflow) = required.subtractingReportingOverflow(usable)
                guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
                result.append(
                    FundingGap(
                        id: account.id, name: account.name, firstShortDay: first,
                        amountFen: shortfall))
            }
        }
        return result.sorted { $0.firstShortDay < $1.firstShortDay }
    }

    struct Trial: Sendable {
        let projection: SpendingPlan.Projection
        let dailyFen: Int64
        let dueOn: String?
        let insufficientCash: Bool
        let exceedsLimit: Bool
        let payerGap: FundingGap?
    }

    func simulate(amountFen: Int64, credit: CreditAccount? = nil) throws -> Trial {
        guard amountFen > 0 else { throw PlanningError.invalidAmount }
        guard projection != nil, let cash = inputs.cashFen else { throw PlanningError.unavailable }
        var simulation = inputs
        var due: String?
        var payerGap: FundingGap?
        if let credit {
            guard
                let close = CreditCycle.closingDay(
                    for: window.today, statementDay: credit.statementDay, after: credit.statements.first?.closesOn),
                let day = CreditCycle.dueDay(for: close, paymentDay: credit.paymentDay)
            else { throw PlanningError.invalidDate }
            due = day
            if let payer = credit.payFromID, window.includes(day) {
                let purchase = CreditDue(
                    id: "trial.\(credit.id)", name: credit.name, dueOn: day, payerID: payer, amountFen: amountFen,
                    estimated: true, creditID: credit.id, statementID: nil)
                payerGap = try Self.fundingGaps(
                    accounts: accounts, bills: dueBills,
                    payments: payments.filter { window.includes($0.dueOn) } + [purchase]
                ).first { $0.id == payer }
            }
            simulation.debts.append(
                .init(
                    id: "trial.\(credit.id)", policy: settings.reserveFutureCredit ? .fullPrincipal : .currentPeriod,
                    installments: [.init(sequence: 1, dueInWindow: window.includes(day), principalFen: amountFen)]))
        } else {
            let (after, overflow) = cash.subtractingReportingOverflow(amountFen)
            guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
            simulation.cashFen = after
        }
        let result = try simulation.project()
        return Trial(
            projection: result, dailyFen: max(0, result.discretionaryFen) / Int64(window.days), dueOn: due,
            insufficientCash: credit == nil && amountFen > cash,
            exceedsLimit: credit?.availableFen.map { amountFen > $0 } ?? false, payerGap: payerGap)
    }
}
