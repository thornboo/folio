import Foundation

/// A subscription annotates a recurring bill. Only its bill reserves cash.
struct Subscription: Identifiable, Sendable {
    let id: String
    let operationID: String
    let name: String
    let amountFen: Int64
    let autoRenew: Bool
    let reminderDays: Int
    let stoppedAt: Int64?
    let seriesStopped: Bool
    let nextBill: PlannedBill?

    var isActive: Bool { stoppedAt == nil && !seriesStopped }

    var reminderOn: String? {
        guard isActive, let due = nextBill?.dueOn, let date = CreditCycle.date(due, timeZone: .gmt) else { return nil }
        return BusinessDay.local(date.addingTimeInterval(-Double(reminderDays) * 86_400), timeZone: .gmt)
    }
}

struct SubscriptionCandidate: Identifiable, Sendable {
    let id: String
    let name: String
    let amountFen: Int64
    let accountID: String?
    let dueOn: String
    let recurrence: PlanRecurrence
    let anchorDay: Int
}

extension LedgerSnapshot {
    var activeSubscriptions: [Subscription] { subscriptions.filter(\.isActive) }

    var subscriptionDueCount: Int {
        subscriptions.count { item in item.reminderOn.map { $0 <= plan.window.today } ?? false }
    }

    /// Show one open occurrence per untracked series, including tracking-only stops.
    var availableSubscriptionBills: [PlannedBill] {
        var seen = Set(subscriptions.filter { $0.isActive || $0.seriesStopped }.map(\.id))
        // The active schedule includes one date past the window. Ended series may still owe older bills.
        let continuing = Set(plan.bills.compactMap { $0.dueOn >= plan.window.endExclusive ? $0.seriesID : nil })
        return plan.bills.filter { bill in
            guard let id = bill.seriesID, continuing.contains(id) else { return false }
            return seen.insert(id).inserted
        }
    }

    /// Three consecutive purchases with the same merchant, account and price are a suggestion only.
    var subscriptionCandidates: [SubscriptionCandidate] {
        struct Key: Hashable {
            let name: String
            let accountID: String
            let amount: Int64
        }
        let known = Set((subscriptions.map(\.name) + plan.bills.map(\.name)).map { $0.lowercased() })
        var groups: [Key: [LedgerEntry]] = [:]
        for entry in entries
        where entry.kind == .expense && !entry.isReversed && !entry.historical
            && entry.businessDay <= plan.window.today && entry.refundedFen == 0 && entry.linkedBill == nil
            && !entry.hasExpenseArrangement
            && entry.linkedWish == nil && !entry.fundLinked && entry.financedPlanID == nil
        {
            guard let name = QuestionLedger.merchant(for: entry, in: self) ?? cleaned(entry.memo),
                RuleSource.identified(name, provider: .bank), !known.contains(name.lowercased())
            else { continue }
            groups[Key(name: name, accountID: entry.draft.accountID, amount: entry.amountFen), default: []].append(
                entry)
        }
        let cash = Set(accounts.map(\.id))
        return groups.compactMap { key, entries -> SubscriptionCandidate? in
            guard entries.count >= 3 else { return nil }
            let recent = entries.sorted { $0.businessDay > $1.businessDay }.prefix(3)
            let days = recent.map(\.businessDay)
            guard let last = recent.first, let anchor = days.compactMap({ Int($0.suffix(2)) }).max(),
                let unit = PlanRecurrence.allCases.first(where: {
                    $0.next(after: days[2], anchorDay: anchor) == days[1]
                        && $0.next(after: days[1], anchorDay: anchor) == days[0]
                }),
                let next = unit.next(after: days[0], anchorDay: anchor), next >= plan.window.today,
                let nextDay = Int(next.suffix(2))
            else { return nil }
            return SubscriptionCandidate(
                id: last.id, name: key.name, amountFen: key.amount,
                accountID: cash.contains(key.accountID) ? key.accountID : nil,
                dueOn: next, recurrence: unit, anchorDay: unit == .weekly ? nextDay : anchor)
        }.sorted { ($0.dueOn, $0.name, $0.id) < ($1.dueOn, $1.name, $1.id) }
    }
}
