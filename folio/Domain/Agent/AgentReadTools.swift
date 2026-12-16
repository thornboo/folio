import Foundation

/// Only opaque source references and reason codes are checkpointed. Amounts and names
/// are resolved again from the current ledger snapshot when a result is displayed.
struct AgentFinding: Equatable, Sendable {
    enum Kind: String, Sendable {
        case review, ambiguous, possibleReturn, refund, link
    }

    let eventID: String
    let kind: Kind
    let transactionID: String?
}

struct AgentBatch: Sendable {
    let batch: ImportBatch
    let events: [ImportEvidence]
}

struct AgentSharedExpense: Identifiable, Sendable {
    let entry: LedgerEntry
    let sources: [StatementSource]
    var id: String { entry.id }
}

struct AgentScenario: Sendable {
    enum Payment: Sendable {
        case cash
        case account(String)
        case credit(String)
    }

    let amountFen: Int64
    let payment: Payment
}

/// The complete capability available to read tools is an immutable value. There is
/// no LedgerStore, SQL connection, model client, or reference to the live session.
struct AgentReadTools: Sendable {
    private struct PurchaseKey: Hashable {
        let account: String
        let merchant: String
    }

    private let snapshot: LedgerSnapshot
    private let cashIDs: Set<String>
    private let purchases: [PurchaseKey: [LedgerEntry]]
    private let incoming: [Int64: [LedgerEntry]]
    let batches: [AgentBatch]
    let sharedExpenses: [AgentSharedExpense]

    init(snapshot: LedgerSnapshot) {
        self.snapshot = snapshot
        cashIDs = Set(snapshot.accounts.map(\.id))
        let pending = Dictionary(grouping: snapshot.imports.pending.filter(\.isPending), by: \.batchID)
        batches = snapshot.imports.batches.filter { !$0.undone }.map {
            AgentBatch(batch: $0, events: pending[$0.id] ?? [])
        }
        var byMerchant = [PurchaseKey: [LedgerEntry]]()
        var returns = [Int64: [LedgerEntry]]()
        var shared = [AgentSharedExpense]()
        for entry in snapshot.entries where !entry.isReversed {
            if entry.kind == .income || entry.kind == .refund {
                returns[entry.amountFen, default: []].append(entry)
            }
            guard entry.kind == .expense, !entry.historical else { continue }
            let links = (snapshot.imports.linked[entry.id] ?? []).filter { !$0.undone && $0.state == "accepted" }
            let providers = Set(links.map(\.source))
            if providers.count > 1 {
                shared.append(AgentSharedExpense(entry: entry, sources: providers.sorted { $0.rawValue < $1.rawValue }))
            }
            for merchant in Set(links.map(\.line.merchant)) {
                let key = PurchaseKey(account: entry.draft.accountID, merchant: merchant)
                byMerchant[key, default: []].append(entry)
            }
        }
        purchases = byMerchant
        incoming = returns
        sharedExpenses = shared
    }

    func smallSpending(limitFen: Int64) throws -> SmallSpending {
        try SmallSpending(entries: snapshot.entries, today: snapshot.plan.window.today, limitFen: limitFen)
    }

    var available: SpendingPlan.Projection? { snapshot.plan.projection }

    func simulate(_ scenario: AgentScenario) throws -> CashPlan.Trial {
        switch scenario.payment {
        case .cash: return try snapshot.plan.simulate(amountFen: scenario.amountFen)
        case .account(let id):
            guard cashIDs.contains(id) else { throw LedgerError.invalidAccount }
            return try snapshot.plan.simulate(amountFen: scenario.amountFen, cashAccountID: id)
        case .credit(let id):
            guard let card = snapshot.creditAccounts.first(where: { $0.id == id }) else {
                throw LedgerError.invalidAccount
            }
            return try snapshot.plan.simulate(amountFen: scenario.amountFen, credit: card)
        }
    }

    func candidates(for event: ImportEvidence) -> AgentFinding {
        func result(_ kind: AgentFinding.Kind, _ target: String? = nil) -> AgentFinding {
            AgentFinding(eventID: event.id, kind: kind, transactionID: target)
        }

        let line = event.line
        guard event.isPending, event.state == "pending", event.acceptedVersionFen == nil,
            !event.hasActiveEntry, event.conflictsWith == nil, line.externalID != nil, !line.dateOnly,
            let account = event.accountID, line.merchant != event.source.name, line.merchant.count >= 2,
            !line.merchant.contains("••••")
        else { return result(.review) }

        let refund = line.kind == .refund && event.reason == .refund && line.direction == .incoming
        let expense = line.kind.ordinary == .expense && line.direction == .outgoing && event.reason == .candidate
        guard (refund && cashIDs.contains(account)) || expense else { return result(.review) }

        let key = PurchaseKey(account: account, merchant: line.merchant)
        var candidate: LedgerEntry?
        for entry in purchases[key] ?? [] {
            let links = snapshot.imports.linked[entry.id] ?? []
            guard
                links.contains(where: {
                    !$0.undone && $0.state == "accepted" && $0.line.kind.ordinary == .expense
                        && $0.line.externalID != nil && !$0.line.dateOnly && $0.line.merchant == line.merchant
                        && $0.accountID == account && $0.line.amountFen == entry.amountFen
                        && ($0.source != event.source || $0.scope == event.scope)
                })
            else { continue }
            if refund {
                guard event.canRefund(entry),
                    links.contains(where: {
                        $0.source == event.source && $0.scope == event.scope && $0.line.merchant == line.merchant
                    })
                else { continue }
            } else {
                guard entry.businessDay == line.day, abs(entry.occurredAt.timeIntervalSince(line.date)) <= 120,
                    links.count == 1, let other = links.first, (other.source == .bank) != (event.source == .bank),
                    event.canMatch(entry, supportedBy: links)
                else { continue }
            }
            if candidate != nil { return result(.ambiguous) }
            candidate = entry
        }
        guard let candidate else { return result(.review) }
        if refund,
            event.potentialReturn(
                for: candidate, in: incoming[line.amountFen] ?? [], linked: snapshot.imports.linked) != nil
        {
            return result(.possibleReturn)
        }
        return result(refund ? .refund : .link, candidate.id)
    }
}
