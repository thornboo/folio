/// A point-in-time projection. Neither displaying it nor trying a purchase touches the journal.
struct CashPlan: Sendable {
    let window: PlanningWindow
    let settings: PlanningSettings
    let bills: [PlannedBill]
    /// The outlook needs every occurrence, while the current plan lists only
    /// the next open bill per series after its own cutoff.
    let outlookBills: [PlannedBill]
    let payments: [CreditDue]
    let gaps: [FundingGap]
    let projection: SpendingPlan.Projection?
    let issue: PlanningError?
    private let inputs: SpendingPlan
    let spentToday: Int64
    private let accounts: [LedgerAccount]

    var cashFen: Int64? { inputs.cashFen }
    var fixedPaymentsFen: Int64 { inputs.fixedPaymentsFen }
    var wishesFen: Int64 { inputs.wishesFen }
    var savingsFen: Int64 { inputs.savingsFen }
    var livingCostFen: Int64? { inputs.remainingLivingCostFen }
    var dailyFen: Int64? { projection.map { max(0, $0.discretionaryFen) / Int64(window.days) } }
    var dueBills: [PlannedBill] { bills.filter { window.includes($0.dueOn) } }
    var hasEstimates: Bool { payments.contains { $0.estimated && window.includes($0.dueOn) } }

    /// The projection already pays the whole installment. Only interest and
    /// fees will later count as spending against a total expense budget.
    func dueCharges(before end: String) throws -> Int64 {
        var charges: Int64 = 0
        for debt in inputs.debts {
            for item in debt.installments where item.dueInWindow && (item.dueOn ?? window.today) < end {
                charges = try sumFen(charges, item.interestFen, item.feeFen)
            }
        }
        return charges
    }

    init(
        window: PlanningWindow, settings: PlanningSettings, cashFen: Int64?,
        accounts: [LedgerAccount] = [], bills: [PlannedBill] = [], payments: [CreditDue] = [],
        debts: [SpendingPlan.Debt] = [], wishesFen: Int64 = 0, savingsFen: Int64 = 0, spentToday: Int64 = 0,
        issue: PlanningError? = nil, outlookBills: [PlannedBill]? = nil
    ) {
        self.window = window
        self.settings = settings
        self.spentToday = spentToday
        self.accounts = accounts
        self.bills = bills
        self.outlookBills = outlookBills ?? bills
        self.payments = payments
        var input = SpendingPlan(
            cashFen: cashFen, fixedPaymentsFen: 0, debts: debts,
            emergencyFen: settings.emergencyFen, wishesFen: wishesFen, savingsFen: savingsFen)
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

    /// A scheduled payment consumes its earmark on the same day it reduces
    /// cash. Undated debt stays protected without an invented payment date.
    func outlookReserves() throws -> (initial: Int64, releases: [String: Int64]) {
        var total = try sumFen(inputs.emergencyFen, inputs.wishesFen, inputs.savingsFen)
        var releases: [String: Int64] = [:]
        for debt in inputs.debts {
            _ = try debt.coverage { due, amount in
                total = try sumFen(total, amount)
                if let due {
                    let day = max(window.today, due)
                    releases[day] = try sumFen(releases[day, default: 0], amount)
                }
            }
        }
        return (total, releases)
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
        let amountFen: Int64
        let cardCreditUsedFen: Int64
        var paymentFen: Int64 { amountFen - cardCreditUsedFen }
        let cashFen: Int64
        let spentToday: Int64
        let livingCostFen: Int64?
        let creditName: String?
        let dailyFen: Int64
        let dueOn: String?
        let insufficientCash: Bool
        let exceedsLimit: Bool
        let payerGap: FundingGap?
    }

    func simulate(
        amountFen: Int64, credit: CreditAccount? = nil, applyingWishFen: Int64 = 0, cashAccountID: String? = nil,
        countsAsLiving: Bool = false
    ) throws -> Trial {
        guard amountFen > 0, applyingWishFen >= 0, applyingWishFen <= inputs.wishesFen else {
            throw PlanningError.invalidAmount
        }
        guard projection != nil, let cash = inputs.cashFen else { throw PlanningError.unavailable }
        guard credit == nil || cashAccountID == nil else { throw LedgerError.invalidAccount }
        var simulation = inputs
        var insufficient = credit == nil && amountFen > cash
        // The whole earmark leaves the wish, even if the actual purchase costs less.
        simulation.wishesFen -= applyingWishFen
        var due: String?
        var payerGap: FundingGap?
        let cardCreditUsed = min(amountFen, credit?.availableCreditBalanceFen ?? 0)
        if let credit {
            guard
                let close = CreditCycle.closingDay(
                    for: window.today, statementDay: credit.statementDay, after: credit.statements.first?.closesOn),
                let day = CreditCycle.dueDay(for: close, paymentDay: credit.paymentDay)
            else { throw PlanningError.invalidDate }
            let principal = amountFen - cardCreditUsed
            due = principal > 0 ? day : nil
            if principal > 0, let payer = credit.payFromID, window.includes(day) {
                let purchase = CreditDue(
                    id: "trial.\(credit.id)", name: credit.name, dueOn: day, payerID: payer, amountFen: principal,
                    estimated: true, creditID: credit.id, statementID: nil)
                payerGap = try Self.fundingGaps(
                    accounts: accounts, bills: dueBills,
                    payments: payments.filter { window.includes($0.dueOn) } + [purchase]
                ).first { $0.id == payer }
            }
            simulation.debts.append(
                .init(
                    id: "trial.\(credit.id)", policy: settings.reserveFutureCredit ? .fullPrincipal : .currentPeriod,
                    installments: [.init(sequence: 1, dueInWindow: window.includes(day), principalFen: principal)],
                    earmarkedFen: min(principal, applyingWishFen)))
        } else {
            let (after, overflow) = cash.subtractingReportingOverflow(amountFen)
            guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
            simulation.cashFen = after
            if let cashAccountID {
                guard let payer = accounts.first(where: { $0.id == cashAccountID }) else {
                    throw LedgerError.invalidAccount
                }
                insufficient = amountFen > payer.availableToPayFen
                if !insufficient {
                    let remaining = LedgerAccount(
                        id: payer.id, name: payer.name, kind: payer.kind, balanceFen: payer.balanceFen - amountFen,
                        heldFen: payer.heldFen, openingDay: payer.openingDay)
                    payerGap = try Self.fundingGaps(
                        accounts: [remaining], bills: dueBills, payments: payments.filter { window.includes($0.dueOn) }
                    ).first
                }
            }
        }
        let spent = countsAsLiving ? try sumFen(spentToday, amountFen) : spentToday
        if countsAsLiving {
            simulation.remainingLivingCostFen = try settings.remainingLivingCost(in: window, spentToday: spent)
        }
        let result = try simulation.project()
        return Trial(
            projection: result, amountFen: amountFen, cardCreditUsedFen: cardCreditUsed,
            cashFen: simulation.cashFen ?? cash,
            spentToday: spent, livingCostFen: simulation.remainingLivingCostFen, creditName: credit?.name,
            dailyFen: max(0, result.discretionaryFen) / Int64(window.days), dueOn: due,
            insufficientCash: insufficient,
            exceedsLimit: credit?.purchaseCapacityFen.map { amountFen > $0 } ?? false, payerGap: payerGap)
    }
}
