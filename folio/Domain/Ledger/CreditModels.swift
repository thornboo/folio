import Foundation

extension AccountKind {
    var isCredit: Bool { self == .creditCard || self == .payLater }
}

/// A purchase or the portion of debt already owed when the user began tracking the account.
struct CreditItem: Identifiable, Sendable {
    let id: String
    let businessDay: String
    let memo: String?
    let isOpening: Bool
    let amountFen: Int64
    let remainingFen: Int64
}

struct CreditStatement: Identifiable, Sendable {
    let id: String
    let closesOn: String
    let dueOn: String
    let amountFen: Int64
    let remainingFen: Int64
    let items: [CreditItem]
    let hasPaymentHistory: Bool

    var paidFen: Int64 { amountFen - remainingFen }
    var isPaid: Bool { remainingFen == 0 }

    func isOverdue(on day: String) -> Bool { !isPaid && dueOn < day }
}

struct CreditTerms: Equatable, Sendable {
    let limitFen: Int64?
    let statementDay: Int
    let paymentDay: Int
    let payFromID: String?
}

struct CreditAccount: Identifiable, Sendable, AccountOpening {
    let id: String
    let name: String
    let kind: AccountKind
    let openingDay: String
    let limitFen: Int64?
    let statementDay: Int
    let paymentDay: Int
    let payFromID: String?
    let outstandingFen: Int64
    let unbilledFen: Int64
    /// Oldest purchases first, newest statements first.
    let unbilled: [CreditItem]
    let statements: [CreditStatement]
    var openingThrough: Int64?

    var terms: CreditTerms {
        CreditTerms(limitFen: limitFen, statementDay: statementDay, paymentDay: paymentDay, payFromID: payFromID)
    }

    var billedFen: Int64 { outstandingFen - unbilledFen }
    var availableFen: Int64? { limitFen.map { max(0, $0 - outstandingFen) } }
    var overLimitFen: Int64 { max(0, outstandingFen - (limitFen ?? outstandingFen)) }
    var nextUnpaid: CreditStatement? {
        statements.filter { !$0.isPaid }.min { $0.dueOn < $1.dueOn }
    }
    var suggestedClosingDay: String? {
        guard let first = unbilled.first else { return nil }
        return CreditCycle.closingDay(
            for: first.businessDay, statementDay: statementDay, after: statements.first?.closesOn)
    }
}

enum CreditError: Error, Equatable {
    case invalidSchedule, invalidLimit, overLimit, invalidPayer
    case invalidStatementDates, alreadyClosed, noPurchases, statementMismatch
    case statementUnavailable, invalidRepayment, insufficientFunds, billedPurchase
    case statementInUse, staleSelection
}

extension Collection where Element == CreditItem {
    func total(_ field: KeyPath<CreditItem, Int64>) throws -> Int64 {
        try reduce(Int64.zero) { sum, item in
            let (value, overflow) = sum.addingReportingOverflow(item[keyPath: field])
            guard !overflow else { throw LedgerError.invalidAmount }
            return value
        }
    }
}
