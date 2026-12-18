import Foundation

/// The address of savings matters to scheduled debits, but a shortfall on
/// an individual card must never be subtracted from household cash again.
struct FundingLocation: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let availableFen: Int64
    let bookedFen: Int64
    let savingsFen: Int64
    let firstShortDay: String?
    let roomFen: Int64
    let shortfallFen: Int64

    static func accounts(in snapshot: LedgerSnapshot) throws -> [Self] {
        let plan = snapshot.plan
        var charges = [String: [(day: String, amount: Int64)]]()
        for bill in plan.dueBills {
            if let payer = bill.accountID { charges[payer, default: []].append((bill.dueOn, bill.amountFen)) }
        }
        for item in plan.payments where plan.window.includes(item.dueOn) {
            if let payer = item.payerID { charges[payer, default: []].append((item.dueOn, item.amountFen)) }
        }
        guard Set(charges.keys).isSubset(of: Set(snapshot.accounts.map(\.id))) else {
            throw PlanningError.unavailable
        }
        return try snapshot.accounts.map { account in
            let (available, underflow) = account.balanceFen.subtractingReportingOverflow(account.heldFen)
            guard !underflow else { throw SpendingPlan.Failure.amountOverflow }
            let saved = snapshot.savings.reservedFen(in: account.id)
            var first = saved > available ? plan.window.today : nil
            var required = saved
            for payment in (charges[account.id] ?? []).sorted(by: { $0.day < $1.day }) {
                required = try sumFen(required, payment.amount)
                if first == nil && required > available { first = max(payment.day, plan.window.today) }
            }
            let (net, overflow) = available.subtractingReportingOverflow(required)
            guard !overflow, net != .min else { throw SpendingPlan.Failure.amountOverflow }
            return FundingLocation(
                id: account.id, name: account.name, availableFen: available, bookedFen: required - saved,
                savingsFen: saved, firstShortDay: first, roomFen: max(0, net),
                shortfallFen: max(0, -net))
        }
    }
}

/// Reuse the reconciled calendar and the posted history while the user edits
/// a hypothetical amount. Nothing here changes the journal or its reservations.
struct FundingBasis: Sendable {
    let revision: UUID
    let limitFen: Int64
    let forecast: CashForecast
    let locations: [FundingLocation]
    let pendingCount: Int
    let pace: SpendingPace
    let roomFen: Int64?
    let spentToday: Int64
    let livingTodayFen: Int64
    let livingWeekFen: Int64
    let book: SavingsBook
    let wishes: [Wish]
    let cashPlan: CashPlan

    init(snapshot: LedgerSnapshot, limitFen: Int64) throws {
        let plan = snapshot.plan
        guard !snapshot.accounts.isEmpty, plan.issue == nil, let projection = plan.projection,
            snapshot.cashFen == plan.cashFen, plan.savingsFen == snapshot.savings.totalFen,
            plan.spentToday >= 0
        else { throw PlanningError.unavailable }
        let forecast = try CashForecast(plan: plan)
        let locations = try FundingLocation.accounts(in: snapshot)
        self.forecast = forecast
        self.locations = locations
        revision = snapshot.revision
        self.limitFen = limitFen
        pendingCount = snapshot.imports.pending.count
        pace = try SpendingPace(entries: snapshot.entries, today: plan.window.today, limitFen: limitFen)
        spentToday = pace.todayFen
        livingTodayFen = try Self.living(in: plan, through: 1)
        livingWeekFen = try Self.living(in: plan, through: 7)
        // An incomplete ledger can still answer an explicitly labelled trial.
        // It must not produce a proposal to reserve money.
        if pendingCount == 0, plan.gaps.isEmpty, locations.allSatisfy({ $0.shortfallFen == 0 }),
            forecast.budgetGapFen == 0
        {
            roomFen = projection.availableToAllocateFen
        } else {
            roomFen = nil
        }
        book = snapshot.savings
        wishes = snapshot.wishes
        cashPlan = plan
    }

    func cost(perDay: Int64, through days: Int) throws -> Int64 {
        // Shopping uses today's flexible allowance but cannot replace meals and transport.
        let total = try Self.living(in: cashPlan, through: days, atLeast: perDay)
        let first = max(livingTodayFen, perDay - cashPlan.spentToday)
        let adjusted = max(livingTodayFen, perDay - spentToday)
        return try sumFen(total - first, adjusted)
    }

    private static func living(in plan: CashPlan, through days: Int, atLeast daily: Int64 = 0) throws -> Int64 {
        let window = plan.window
        guard days < window.days else {
            return try plan.settings.remainingLivingCost(in: window, spentToday: plan.spentToday, atLeast: daily) ?? 0
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(window.today, timeZone: .gmt),
            let end = calendar.date(byAdding: .day, value: days, to: start),
            let prefix = PlanningWindow(today: window.today, cadence: .once(BusinessDay.local(end, timeZone: .gmt)))
        else { throw PlanningError.invalidDate }
        return try plan.settings.remainingLivingCost(in: prefix, spentToday: plan.spentToday, atLeast: daily) ?? 0
    }
}
