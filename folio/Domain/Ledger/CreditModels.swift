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
    /// Billable now, or the amount confirmed when this item was issued.
    var amountFen: Int64
    var remainingFen: Int64
    let paidFen: Int64
    let refundedFen: Int64
    var financedFen: Int64 = 0
}

struct CreditStatement: Identifiable, Sendable {
    let id: String
    let closesOn: String
    let dueOn: String
    let amountFen: Int64
    let remainingFen: Int64
    let items: [CreditItem]
    let hasPaymentHistory: Bool

    /// Only actual payments, net of their reversals. A return is not a payment.
    let paidFen: Int64
    let refundedFen: Int64
    var isPaid: Bool { remainingFen == 0 }
    var financedFen: Int64 = 0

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
    /// Refunded value still held by this issuer, unavailable to other accounts.
    var creditBalanceFen: Int64 = 0
    var history = CreditHistory()
    /// All active holds consume capacity. Only confirmed charges also claim the card's surplus.
    var heldFen: Int64 = 0
    var pendingExpenseFen: Int64 = 0
    var installmentFen: Int64 = 0

    var terms: CreditTerms {
        CreditTerms(limitFen: limitFen, statementDay: statementDay, paymentDay: paymentDay, payFromID: payFromID)
    }

    var billedFen: Int64 { outstandingFen - unbilledFen - installmentFen }
    var availableFen: Int64? { limitFen.map { max(0, max(0, $0 - outstandingFen) - heldFen) } }
    var availableCreditBalanceFen: Int64 { max(0, creditBalanceFen - pendingExpenseFen) }
    var purchaseCapacityFen: Int64? { purchaseCapacity(releasing: 0) }

    /// Settlement replaces its own hold. Subtract other holds before clamping,
    /// since a hold can also encumber surplus above the issuer's credit limit.
    func purchaseCapacity(releasing amount: Int64) -> Int64? {
        guard let limitFen else { return nil }
        let remainingHolds = heldFen - min(heldFen, max(0, amount))
        let room = max(0, limitFen - outstandingFen) - remainingHolds
        return max(0, min(room, Int64.max - creditBalanceFen) + creditBalanceFen)
    }

    var overLimitFen: Int64 { max(0, outstandingFen - (limitFen ?? outstandingFen)) }
    var nextUnpaid: CreditStatement? {
        statements.filter { !$0.isPaid }.min { $0.dueOn < $1.dueOn }
    }

    func billable(on day: String) throws -> [CreditItem] {
        if let items = try history.items(on: day, through: nil, statement: nil) { return items }
        return unbilled.filter { $0.businessDay <= day }
    }

    func payable(_ statement: CreditStatement, on day: String, through seconds: Int64) throws -> [CreditItem] {
        try history.items(on: day, through: seconds, statement: statement.id) ?? statement.items
    }

    func payableFen(_ statement: CreditStatement, at date: Date) throws -> Int64 {
        try payable(statement, on: BusinessDay.local(date), through: Int64(date.timeIntervalSince1970))
            .total(\.remainingFen)
    }

    func allowsEarlierPayment(_ statement: CreditStatement) -> Bool {
        guard statement.isPaid, !history.movements.isEmpty else { return false }
        let items = try? payable(statement, on: statement.closesOn, through: .min)
        return items?.contains { $0.remainingFen > 0 } == true
    }

    var suggestedClosingDay: String? {
        let lastClose = statements.first?.closesOn
        if let first = unbilled.first {
            return CreditCycle.closingDay(for: first.businessDay, statementDay: statementDay, after: lastClose)
        }
        // A fully offset purchase needs no regular bill. Offer backfill only
        // when there was still principal on a previous closing day.
        guard let lastMovement = history.movements.map(\.day).max() else { return nil }
        var checkedThrough = ""
        for position in history.positions where position.statement == nil {
            let purchaseDay = position.item.businessDay
            guard purchaseDay > checkedThrough else { continue }
            guard let close = CreditCycle.closingDay(for: purchaseDay, statementDay: statementDay, after: lastClose),
                close < lastMovement
            else { break }
            if (try? billable(on: close).isEmpty) == false { return close }
            checkedThrough = close
        }
        return nil
    }
}

/// An export may contain the refund before the user has entered the earlier
/// bill or payment. Reconstruct only those cutoffs affected by later activity.
struct CreditHistory: Sendable {
    struct Movement: Sendable {
        /// A balance decrease applies to the account, not to a named purchase.
        let purchase: String?
        let day: String
        let seconds: Int64
        let amount: Int64
        let isPayment: Bool
    }
    struct Position: Sendable {
        let item: CreditItem
        let statement: String?
        let net: Int64
    }
    var movements: [Movement] = []
    var positions: [Position] = []

    /// At closing exclude later returns and payments. For a backdated payment
    /// keep every existing payment allocated, so the same principal cannot be
    /// paid twice. Later refunds and balance credits can increase the cap.
    func items(on day: String, through seconds: Int64?, statement: String?) throws -> [CreditItem]? {
        var later = [String: Int64]()
        var surplus: Int64 = 0
        var excludedCredit = false
        for event in movements where seconds == nil || !event.isPayment {
            let after = event.day > day || (event.day == day && event.seconds > (seconds ?? .max))
            if let purchase = event.purchase {
                if after { later[purchase] = try sumFen(later[purchase] ?? 0, event.amount) }
            } else if after {
                excludedCredit = true
            } else {
                surplus = try sumFen(surplus, event.amount)
            }
        }
        guard excludedCredit || !later.isEmpty else { return nil }
        var eligible: [(Position, Int64)] = []
        for position in positions where position.item.businessDay <= day {
            let (net, overflow) = position.net.addingReportingOverflow(later[position.item.id] ?? 0)
            guard !overflow, net != .min else { throw LedgerError.inconsistentData }
            if net < 0 { surplus = try sumFen(surplus, -net) }
            if net > 0 { eligible.append((position, net)) }
        }
        return eligible.compactMap { position, net in
            // Same immutable purchase order as v_payable_installments.
            let offset = min(surplus, net)
            surplus -= offset
            guard net > offset, position.statement == statement else { return nil }
            var item = position.item
            item.remainingFen = net - offset
            if statement == nil { item.amountFen = item.remainingFen }
            return item
        }
    }
}

enum CreditError: Error, Equatable {
    case invalidSchedule, invalidLimit, overLimit, invalidPayer
    case invalidStatementDates, alreadyClosed, noPurchases, statementMismatch
    case statementUnavailable, invalidRepayment, insufficientFunds, billedPurchase
    case statementInUse, staleSelection, invalidRefund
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
