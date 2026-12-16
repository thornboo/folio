import Foundation
import GRDB

extension LedgerStore {
    /// Rebuild the proposal under the write lock. Even a small change to the displayed balance
    /// or priorities requires a new confirmation. All lines share one immutable operation.
    func applyWishAllocation(_ proposal: WishAllocation, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard
                try command.beginPlanChange(
                    db, field: "wishAllocation", values: proposal.fields,
                    action: proposal.releasing ? "release" : "reserve")
            else { return }
            let latest = try WishAllocation(
                wishes: WishQueries.all(db, history: false), plan: PlanningQueries.plan(db, today: command.day),
                hasPending: !ImportQueries.inbox(db).pending.isEmpty, limitFen: proposal.totalFen)
            guard latest == proposal else { throw WishError.allocationChanged }
            for line in proposal.lines {
                try command.updateWish(db, goal: line.id, status: line.status)
                try command.moveWishMoney(db, goal: line.id, amount: line.changeFen)
            }
        }
    }
}

extension WishAllocation {
    fileprivate var fields: [String?] {
        var values: [String?] = [
            today, endExclusive, String(discretionaryFen), livingCostFen.map(String.init),
            String(budgetFen), String(totalFen),
        ]
        for line in lines {
            values += [line.id, String(line.revision), String(line.beforeFen), String(line.changeFen)]
        }
        return values
    }
}
