/// Shared in-memory totals for a single ledger snapshot.
struct SavingsBook: Sendable {
    let goals: [SavingsGoal]
    let totalFen: Int64
    let monthlyNetFen: Int64
    let monthlyIncomeFen: Int64?
    private let positions: [String: Int64]
    private let canSuggest: Bool

    init(
        goals: [SavingsGoal], today: String, entries: [LedgerEntry], accounts: [LedgerAccount], hasPending: Bool
    ) throws {
        self.goals = goals
        var balances = [String: Int64]()
        var total: Int64 = 0
        var net: Int64 = 0
        for goal in goals {
            total = try sumFen(total, goal.reservedFen)
            net = try Self.add(net, goal.monthlyNetFen)
            for (key, amount) in goal.positions {
                balances[key] = try sumFen(balances[key, default: 0], amount)
            }
        }
        positions = balances
        totalFen = total
        monthlyNetFen = net
        let month = today.prefix(7)
        monthlyIncomeFen = try? entries.lazy.filter {
            $0.kind == .income && !$0.isReversed && !$0.historical
                && $0.businessDay <= today && $0.businessDay.hasPrefix(month)
        }.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
        canSuggest = !hasPending && accounts.allSatisfy { balances[$0.id, default: 0] <= $0.availableToPayFen }
    }

    static func add(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
        return value
    }

    func reservedFen(in accountID: String) -> Int64 { positions[accountID, default: 0] }

    /// Keep enough of an outgoing transfer for money already earmarked for other goals.
    /// If the original account can still cover them, the entire remainder is available.
    static func transferLimit(
        unassignedFen: Int64, source: LedgerAccount, reservedFen: Int64, goal: SavingsGoal
    ) -> Int64 {
        let existing = goal.positions[source.id, default: 0]
        let others = max(0, reservedFen - existing)
        let uncovered = max(0, others - source.availableToPayFen)
        return min(unassignedFen, max(existing, unassignedFen - uncovered))
    }

    struct Suggestion: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let amountFen: Int64
    }

    /// The goal detail and personal plan share one creation-order allocation.
    /// Capping the whole list avoids recommending the same margin to two goals.
    func suggestions(in plan: CashPlan, limitFen: Int64 = .max) -> [Suggestion] {
        guard canSuggest, plan.gaps.isEmpty, let available = plan.projection?.availableToAllocateFen else {
            return []
        }
        var room = min(available, limitFen)
        var result = [Suggestion]()
        for item in goals.reversed() where !item.draft.paused {
            guard room > 0 else { break }
            guard let amount = item.monthlyAmount(incomeFen: monthlyIncomeFen) else { continue }
            let left = max(0, amount - max(0, item.monthlyNetFen))
            let part = min(room, left, item.maximumAddition(in: plan))
            guard part > 0 else { continue }
            result.append(Suggestion(id: item.id, name: item.draft.name, amountFen: part))
            room -= part
        }
        return result
    }

    func suggestionFen(for goal: SavingsGoal, in plan: CashPlan) -> Int64? {
        suggestions(in: plan).first { $0.id == goal.id }?.amountFen
    }

    func transfers(for goal: SavingsGoal, in snapshot: LedgerSnapshot) -> [LedgerEntry] {
        let used = Set(goal.events.filter { !$0.isUndone }.compactMap(\.transferID))
        let openings = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.openingDay) })
        return snapshot.entries.filter { entry in
            guard entry.unassignedTransferFen > 0, !used.contains(entry.id),
                let destination = entry.draft.destinationID,
                openings[entry.draft.accountID] != nil, let day = openings[destination]
            else { return false }
            return entry.businessDay >= day && entry.businessDay <= snapshot.plan.window.today
        }
    }
}
