import Foundation

struct SavingsDraft: Equatable, Sendable {
    var name: String
    var targetFen: Int64?
    var targetDay: String?
    var monthlyFen: Int64?
    var incomePercent: Int?
    var paused = false

    func validated() throws -> SavingsDraft {
        var draft = self
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(draft.name.unicodeScalars.count), !draft.name.contains("\0") else {
            throw SavingsError.invalidName
        }
        if let targetFen, targetFen <= 0 { throw SavingsError.invalidAmount }
        if let targetDay, CreditCycle.date(targetDay, timeZone: .gmt) == nil { throw SavingsError.invalidDate }
        if let monthlyFen, monthlyFen <= 0 || incomePercent != nil { throw SavingsError.invalidPlan }
        if let incomePercent, !(1...100).contains(incomePercent) { throw SavingsError.invalidPlan }
        return draft
    }
}

/// A transfer refers to a posted journal, never to a new debit. Only the part beyond
/// the existing earmark increases savings. The confirmed split is checked again at write time.
enum SavingsMovement: Equatable, Sendable {
    case reserve(accountID: String, amountFen: Int64)
    case transfer(entryID: String, amountFen: Int64, movedFen: Int64)
    case withdraw(accountID: String, amountFen: Int64, transferID: String?)
}

struct SavingsEvent: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case reserve, transfer, withdraw
    }

    let id: String
    let day: String
    let kind: Kind
    let accountID: String
    let destinationID: String?
    let transferID: String?
    let amountFen: Int64
    let movedFen: Int64
    let isUndone: Bool

    var changeFen: Int64 { kind == .withdraw ? -amountFen : amountFen - movedFen }

    /// Replay in confirmation order, independent of the bank's posting date.
    func apply(to balances: inout [String: Int64]) throws {
        let held = balances[accountID, default: 0]
        switch kind {
        case .reserve:
            balances[accountID] = try sumFen(held, amountFen)
        case .withdraw:
            guard amountFen <= held else { throw SavingsError.overReserved }
            balances[accountID] = held - amountFen
        case .transfer:
            guard let destinationID, movedFen == min(held, amountFen) else { throw SavingsError.allocationChanged }
            balances[accountID] = held - movedFen
            balances[destinationID] = try sumFen(balances[destinationID, default: 0], amountFen)
        }
    }
}

struct SavingsGoal: Identifiable, Equatable, Sendable {
    let id: String
    let draft: SavingsDraft
    let revision: Int64
    let reservedFen: Int64
    let monthlyNetFen: Int64
    let positions: [String: Int64]
    let events: [SavingsEvent]

    /// Manual confirmation can use known discretionary funds. Pausing only silences suggestions.
    func maximumAddition(in plan: CashPlan) -> Int64 {
        guard let projection = plan.projection else { return 0 }
        let room = projection.availableToAllocateFen ?? max(0, projection.discretionaryFen)
        return min(room, (draft.targetFen ?? Int64.max) - reservedFen)
    }

    /// A later withdrawal or mixed transfer must still have its original funding if we undo this event.
    func canUndo(_ event: SavingsEvent) -> Bool {
        guard !event.isUndone, events.contains(event) else { return false }
        if event.kind == .withdraw && event.amountFen > (draft.targetFen ?? Int64.max) - reservedFen { return false }
        var balances = [String: Int64]()
        do {
            for item in events.reversed() where !item.isUndone && item.id != event.id {
                try item.apply(to: &balances)
            }
            return true
        } catch {
            return false
        }
    }

    func monthlyAmount(incomeFen: Int64?) -> Int64? {
        if let fixed = draft.monthlyFen { return fixed }
        guard let percent = draft.incomePercent, let incomeFen else { return nil }
        // Keep all arithmetic in fen, even for amounts too large to multiply by 100 directly.
        return incomeFen / 100 * Int64(percent) + incomeFen % 100 * Int64(percent) / 100
    }
}

enum SavingsError: Error, Equatable {
    case invalidAmount, invalidName, invalidDate, invalidPlan, overTarget, insufficientRoom, insufficientBalance
    case overReserved, invalidTransfer, allocationChanged, otherSavings, stale, linked, dependent
}
