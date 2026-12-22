import Foundation

enum FinancingKind: String, CaseIterable, Sendable {
    case purchase, statement, consumer, borrow, lend

    var title: String {
        switch self {
        case .purchase: "消费分期"
        case .statement: "账单分期"
        case .consumer: "消费贷款"
        case .borrow: "个人借入"
        case .lend: "个人借出"
        }
    }

    var isCredit: Bool { self == .purchase || self == .statement }
    var isReceivable: Bool { self == .lend }
}

struct FinancingTerms: Equatable, Sendable {
    let principalFen: Int64
    let count: Int
    let firstDueOn: String?
    var interestFen: Int64 = 0
    var feeFen: Int64 = 0
    var policy: SpendingPlan.ReservePolicy = .currentPeriod

    /// Split the quoted contract totals in fen. Keep the original day through short months.
    func schedule() throws -> [FinancingPeriod] {
        guard (1...360).contains(count), principalFen >= Int64(count),
            (try? sumFen(principalFen, interestFen, feeFen)) != nil
        else { throw FinancingError.invalidTerms }
        if case .nextPeriods(let n) = policy, !(1...360).contains(n) {
            throw FinancingError.invalidTerms
        }
        if let firstDueOn {
            guard CreditCycle.date(firstDueOn, timeZone: .gmt) != nil else { throw FinancingError.invalidTerms }
        } else if count != 1 {
            throw FinancingError.invalidTerms
        }

        let day = firstDueOn.flatMap { Int($0.suffix(2)) }
        var due = firstDueOn
        return try (1...count).map { sequence in
            if sequence > 1 {
                guard let day, let previous = due,
                    let next = PlanningWindow.nextMonthly(after: previous, day: day)
                else { throw FinancingError.invalidTerms }
                due = next
            }
            func share(_ amount: Int64) -> Int64 {
                let n = Int64(count)
                return amount / n + (sequence == count ? amount % n : 0)
            }
            return FinancingPeriod(
                id: String(sequence), sequence: sequence, dueOn: due, principalFen: share(principalFen),
                interestFen: share(interestFen), feeFen: share(feeFen))
        }
    }
}

struct FinancingDraft: Equatable, Sendable {
    let kind: FinancingKind
    let name: String
    let cashAccountID: String
    let terms: FinancingTerms
    var sourceID: String?
}

struct FinancingPeriod: Identifiable, Equatable, Sendable {
    let id: String
    let sequence: Int
    let dueOn: String?
    let principalFen: Int64
    let interestFen: Int64
    let feeFen: Int64

    var remainingFen: Int64 { principalFen + interestFen + feeFen }
}

struct FinancingMovement: Equatable, Sendable {
    let planID: String
    let kind: FinancingKind
    let principalFen: Int64
    let interestFen: Int64
    let feeFen: Int64

    var costFen: Int64 { interestFen + feeFen }
}

struct FinancingPayment: Identifiable, Equatable, Sendable {
    let id: String
    let businessDay: String
    let seconds: Int64
    let cashAccountID: String
    let principalFen: Int64
    let interestFen: Int64
    let feeFen: Int64

    var amountFen: Int64 { principalFen + interestFen + feeFen }
    var isWaiver: Bool { amountFen == 0 }
}

struct FinancingPlan: Identifiable, Equatable, Sendable {
    let id: String
    let kind: FinancingKind
    let name: String
    let accountID: String
    let cashAccountID: String
    let sourceID: String?
    let businessDay: String
    let startedAt: Int64
    let terms: FinancingTerms
    let periods: [FinancingPeriod]
    let payments: [FinancingPayment]

    var remainingPrincipalFen: Int64 { periods.reduce(0) { $0 + $1.principalFen } }
    var remainingInterestFen: Int64 { periods.reduce(0) { $0 + $1.interestFen } }
    var remainingFeeFen: Int64 { periods.reduce(0) { $0 + $1.feeFen } }
    var remainingFen: Int64 { remainingPrincipalFen + remainingInterestFen + remainingFeeFen }
    var isPaid: Bool { nextPeriod == nil }
    var nextPeriod: FinancingPeriod? { periods.first { $0.remainingFen > 0 } }
}

enum FinancingPaymentMode: Equatable, Sendable {
    case scheduled
    case principalOnly
    case payoff(interestFen: Int64, feeFen: Int64)
}

enum FinancingError: LocalizedError {
    case invalidTerms, invalidSource, invalidDate, invalidPayment, insufficientFunds
    case hasPayments, latestFirst, financed, planChanged

    var errorDescription: String? {
        switch self {
        case .invalidTerms: "请核对本金、总息费、期数和首期日期，每期本金至少 0.01 元。"
        case .invalidSource: "原消费或账单的待还金额已有变化，请重新选择。"
        case .invalidDate: "请按发生顺序记录，首期日期不能早于合同开始日。"
        case .invalidPayment: "金额超出剩余应付或应收，结清时请核对实际利息和手续费。"
        case .insufficientFunds: "账户可用余额不足，请核对冻结金额或选择其他账户。"
        case .hasPayments: "请先撤销这笔合同下的收还款记录。"
        case .latestFirst: "请先撤销最近一笔收还款。"
        case .financed: "这笔金额已转分期，请先撤销对应的分期。"
        case .planChanged: "合同已变更或已结清，请刷新后重试。"
        }
    }
}
