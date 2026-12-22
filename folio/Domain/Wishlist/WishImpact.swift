import Foundation

/// A read-only "buy today" comparison. It does not complete a wish, release a reserve,
/// advance a cooling period or authorize a transaction.
struct WishImpact: Sendable {
    let priceFen: Int64
    let appliedFen: Int64
    let releasedFen: Int64
    let before: CashForecast
    let after: CashForecast
    let trial: CashPlan.Trial
    let additionalPayerGapFen: Int64
    let futureUnreservedFen: Int64

    var additionalGapFen: Int64 { max(0, after.budgetGapFen - before.budgetGapFen) }
    // A fully funded purchase can leave the budget unchanged yet make an upcoming bill unpayable.
    var additionalCashGapFen: Int64 { max(0, after.cashGapFen - before.cashGapFen) }
    var changesFirstShortDay: Bool {
        guard let day = after.firstBudgetGapDay else { return false }
        return day < (before.firstBudgetGapDay ?? before.window.endExclusive)
    }

    init(
        wish: Wish, in snapshot: LedgerSnapshot, payment: AgentScenario.Payment = .cash,
        priceFen: Int64? = nil, countsAsLiving: Bool = false
    ) throws {
        guard snapshot.wishes.contains(wish) else { throw WishError.stale }
        guard wish.status.isOpen, wish.purchaseID == nil else { throw WishError.closed }
        let price = priceFen ?? wish.draft.targetFen
        guard price > 0, wish.reservedFen >= 0 else { throw WishError.invalidAmount }
        let card: CreditAccount?
        let account: String?
        switch payment {
        case .cash:
            card = nil
            account = nil
        case .account(let id):
            guard snapshot.accounts.contains(where: { $0.id == id }) else { throw LedgerError.invalidAccount }
            card = nil
            account = id
        case .credit(let id):
            guard let credit = snapshot.creditAccounts.first(where: { $0.id == id }) else {
                throw LedgerError.invalidAccount
            }
            card = credit
            account = nil
        }

        let plan = snapshot.plan
        let result = try plan.simulate(
            amountFen: price, credit: card, applyingWishFen: wish.reservedFen, cashAccountID: account,
            countsAsLiving: countsAsLiving)
        self.priceFen = price
        appliedFen = min(result.paymentFen, wish.reservedFen)
        releasedFen = wish.reservedFen - appliedFen
        trial = result
        before = try CashForecast(plan: plan)
        after = try CashForecast(plan: plan, trial: result)
        if let gap = result.payerGap {
            let existing = plan.gaps.first { $0.id == gap.id }?.amountFen ?? 0
            additionalPayerGapFen = max(0, gap.amountFen - existing)
        } else {
            additionalPayerGapFen = 0
        }
        if let day = result.dueOn, !plan.window.includes(day), !plan.settings.reserveFutureCredit {
            futureUnreservedFen = result.paymentFen - appliedFen
        } else {
            futureUnreservedFen = 0
        }
    }
}
