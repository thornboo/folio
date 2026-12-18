/// One optional handoff to a ledger editor. Kept in memory only. The editor
/// can reduce the amount; it cannot move a recommendation to another goal.
struct FundingOffer: Sendable, Equatable {
    enum Destination: Sendable, Equatable {
        case savings(String)
        case unassigned(String)
        case wish(String)
    }

    let destination: Destination
    let maximumFen: Int64
    private let plan: FundingPlan
    private let locations: [FundingLocation]
    private let limitFen: Int64

    init?(_ destination: Destination, plan: FundingPlan, basis: FundingBasis) {
        guard plan.canAllocate else { return nil }
        let maximum: Int64
        switch destination {
        case .savings(let id):
            guard let line = plan.savings.first(where: { $0.id == id }) else { return nil }
            maximum = line.amountFen
        case .unassigned(let id):
            guard let goal = basis.book.goals.first(where: { $0.id == id }), !goal.draft.paused else { return nil }
            let earmarked = plan.savings.first { $0.id == id }?.amountFen ?? 0
            maximum = min(plan.unassignedFen, goal.maximumAddition(in: basis.cashPlan) - earmarked)
        case .wish(let id):
            guard let line = plan.wishes.first(where: { $0.id == id }) else { return nil }
            maximum = line.changeFen
        }
        guard maximum > 0 else { return nil }
        self.destination = destination
        self.maximumFen = maximum
        self.plan = plan
        locations = basis.locations
        limitFen = basis.limitFen
    }

    func roomFen(in accountID: String) -> Int64 {
        min(maximumFen, locations.first { $0.id == accountID }?.roomFen ?? 0)
    }

    func check(savings goalID: String, movement: SavingsMovement, in current: LedgerSnapshot) throws {
        guard destination == .savings(goalID) || destination == .unassigned(goalID),
            case .reserve(let account, let amount) = movement, amount > 0, amount <= roomFen(in: account)
        else { throw PlanningError.planChanged }
        try validate(in: current)
    }

    func check(wish wishID: String, amountFen: Int64, in current: LedgerSnapshot) throws {
        guard destination == .wish(wishID), amountFen > 0, amountFen <= maximumFen
        else { throw PlanningError.planChanged }
        try validate(in: current)
    }

    /// Snapshot revision is a fresh UUID on every read. Compare the calculation
    /// and the actual funding positions again inside the write transaction.
    private func validate(in current: LedgerSnapshot) throws {
        let latest = try FundingBasis(snapshot: current, limitFen: limitFen)
        let recomputed = try FundingPlan(plan.intent, basis: latest)
        guard Self(destination, plan: recomputed, basis: latest) == self else { throw PlanningError.planChanged }
    }
}
