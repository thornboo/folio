/// Single-currency snapshot. Amounts are integer CNY fen. All debt amounts are
/// still outstanding after settlements, and cash excludes unavailable assets.
struct SpendingPlan: Sendable {
    enum ReservePolicy: Equatable, Sendable {
        case currentPeriod
        /// First N outstanding installments, always including all overdue and in-window amounts.
        case nextPeriods(Int)
        /// Protect all remaining principal plus interest and fees already due in this window.
        case fullPrincipal
    }

    struct Installment: Sendable {
        var sequence: Int
        /// Includes overdue payments. The next payday itself is outside the window.
        var dueInWindow: Bool
        var principalFen: Int64
        var interestFen: Int64 = 0
        var feeFen: Int64 = 0
        var dueOn: String?
    }

    struct Debt: Sendable {
        var id: String
        var policy: ReservePolicy
        var installments: [Installment]
        /// Already reserved for this debt, including any converted wish savings.
        var earmarkedFen: Int64 = 0
        /// A confirmed charge awaiting settlement affects the forecast before it becomes posted principal.
        var awaitingSettlement = false
    }

    struct Projection: Sendable {
        let outstandingPrincipalFen: Int64
        let dueFen: Int64
        let extraDebtReserveFen: Int64
        let projectedCashFen: Int64
        let discretionaryFen: Int64
        /// Nil when there is no confirmed living-cost floor. Never auto-allocate in that case.
        let availableToAllocateFen: Int64?
        /// Uncovered living costs only. Any deficit on bills is shown separately.
        let livingShortfallFen: Int64?
    }

    enum Failure: Error, Equatable {
        case unknownCash, negativeAmount, amountOverflow
        case duplicateDebt, invalidSchedule, invalidPolicy, excessEarmark
    }

    var cashFen: Int64?
    /// Unpaid non-debt commitments only. Each installment belongs in debts exactly once.
    var fixedPaymentsFen: Int64
    var debts: [Debt] = []
    var emergencyFen: Int64 = 0
    var wishesFen: Int64 = 0
    var savingsFen: Int64 = 0
    var remainingLivingCostFen: Int64?

    func project() throws -> Projection {
        guard let cashFen else { throw Failure.unknownCash }
        guard (remainingLivingCostFen ?? 0) >= 0 else { throw Failure.negativeAmount }

        var seen = Set<String>()
        var principal: Int64 = 0
        var due: Int64 = 0
        var extra: Int64 = 0
        for debt in debts {
            guard !debt.id.isEmpty else { throw Failure.invalidSchedule }
            guard seen.insert(debt.id).inserted else { throw Failure.duplicateDebt }
            let coverage = try debt.coverage()
            if !debt.awaitingSettlement { principal = try sumFen(principal, coverage.principal) }
            due = try sumFen(due, coverage.due)
            extra = try sumFen(extra, coverage.extra)
        }
        let commitments = try sumFen(fixedPaymentsFen, due)
        // Transfers only move cash between accounts. Protect the outstanding savings balance once.
        let protected = try sumFen(commitments, extra, emergencyFen, wishesFen, savingsFen)
        let (discretionary, overflow) = cashFen.subtractingReportingOverflow(protected)
        guard !overflow else { throw Failure.amountOverflow }
        return Projection(
            outstandingPrincipalFen: principal,
            dueFen: due,
            extraDebtReserveFen: extra,
            projectedCashFen: cashFen - commitments,
            discretionaryFen: discretionary,
            availableToAllocateFen: remainingLivingCostFen.map { discretionary > $0 ? discretionary - $0 : 0 },
            livingShortfallFen: remainingLivingCostFen.map { max(0, $0 - max(0, discretionary)) }
        )
    }
}

extension SpendingPlan.Debt {
    func coverage(onReservation: ((String?, Int64) throws -> Void)? = nil) throws
        -> (principal: Int64, due: Int64, extra: Int64)
    {
        if case .nextPeriods(let count) = policy, count <= 0 { throw SpendingPlan.Failure.invalidPolicy }
        guard earmarkedFen >= 0 else { throw SpendingPlan.Failure.negativeAmount }

        var lastSequence = 0
        var unpaidCount = 0
        var futureSeen = false
        var earmarkLeft = earmarkedFen
        var principal: Int64 = 0
        var due: Int64 = 0
        var futureReserve: Int64 = 0
        for payment in installments {
            guard payment.sequence > lastSequence else { throw SpendingPlan.Failure.invalidSchedule }
            lastSequence = payment.sequence
            let amount = try sumFen(payment.principalFen, payment.interestFen, payment.feeFen)
            guard amount > 0 else { continue }
            unpaidCount += 1
            let covered = min(earmarkLeft, amount)
            earmarkLeft -= covered
            principal = try sumFen(principal, payment.principalFen)
            let required: Int64
            switch policy {
            case .nextPeriods(let count) where unpaidCount <= count:
                required = amount
            case .fullPrincipal:
                required = payment.principalFen
            default:
                required = 0
            }
            // A fee earmarked for this period cannot cover another period's principal.
            let reserved = max(required, covered)
            if reserved > 0 { try onReservation?(payment.dueOn, reserved) }
            if payment.dueInWindow {
                guard !futureSeen else { throw SpendingPlan.Failure.invalidSchedule }
                due = try sumFen(due, amount)
            } else {
                futureSeen = true
                futureReserve = try sumFen(futureReserve, reserved)
            }
        }
        guard earmarkLeft == 0 else { throw SpendingPlan.Failure.excessEarmark }
        return (principal, due, futureReserve)
    }
}

func sumFen(_ amounts: Int64...) throws -> Int64 {
    var total: Int64 = 0
    for amount in amounts {
        guard amount >= 0 else { throw SpendingPlan.Failure.negativeAmount }
        let (next, overflow) = total.addingReportingOverflow(amount)
        guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
        total = next
    }
    return total
}
