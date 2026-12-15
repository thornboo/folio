/// A proposal is a preview. It never initiates a bank transfer or an unprompted allocation.
struct WishAllocation: Equatable, Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let priority: WishPriority
        let targetDay: String?
        let status: WishStatus
        let revision: Int64
        let beforeFen: Int64
        let changeFen: Int64
        var afterFen: Int64 { beforeFen + changeFen }
    }

    let releasing: Bool
    let today: String
    let endExclusive: String
    let discretionaryFen: Int64
    let livingCostFen: Int64?
    let budgetFen: Int64
    let totalFen: Int64
    let lines: [Line]

    var remainingFen: Int64 { budgetFen - totalFen }
    var afterFen: Int64 { discretionaryFen + (releasing ? totalFen : -totalFen) }

    init?(wishes: [Wish], plan: CashPlan, hasPending: Bool, limitFen: Int64? = nil) {
        guard let projection = plan.projection else { return nil }
        let cash = projection.discretionaryFen
        let (shortage, overflow) = (plan.livingCostFen ?? 0).subtractingReportingOverflow(cash)
        guard !overflow else { return nil }
        let release = shortage > 0
        let budget: Int64
        if release {
            budget = shortage
        } else {
            // Never suggest fresh reservations on unconfirmed outgoings or an unknown living floor.
            guard !hasPending, plan.gaps.isEmpty, let room = projection.availableToAllocateFen else { return nil }
            budget = room
        }
        let limit = limitFen ?? budget
        guard limit > 0, limit <= budget else { return nil }
        var left = limit
        var result: [Line] = []
        // Keep the most urgent wishes protected for longest. A paused wish can give money back.
        let ordered = wishes.sorted { release ? Wish.ordered($1, $0) : Wish.ordered($0, $1) }
        for wish in ordered {
            guard wish.status == .saving || (release && wish.status == .paused) else { continue }
            let amount = min(left, release ? wish.reservedFen : wish.remainingFen)
            guard amount > 0 else { continue }
            result.append(
                Line(
                    id: wish.id, name: wish.draft.name, priority: wish.draft.priority, targetDay: wish.draft.targetDay,
                    status: wish.status, revision: wish.revision, beforeFen: wish.reservedFen,
                    changeFen: release ? -amount : amount))
            left -= amount
            if left == 0 { break }
        }
        guard !result.isEmpty else { return nil }
        releasing = release
        today = plan.window.today
        endExclusive = plan.window.endExclusive
        discretionaryFen = cash
        livingCostFen = plan.livingCostFen
        budgetFen = budget
        totalFen = limit - left
        lines = result
    }
}

extension LedgerSnapshot {
    func wishAllocation(limitFen: Int64? = nil) -> WishAllocation? {
        WishAllocation(wishes: wishes, plan: plan, hasPending: !imports.pending.isEmpty, limitFen: limitFen)
    }
}
