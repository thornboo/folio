import Foundation

enum OpeningBasis: Sendable {
    case startOfDay, current
}

/// An instantaneous balance already includes movements up to and including the
/// recorded second. Date-only accounts keep the whole first business day.
protocol AccountOpening {
    var openingDay: String { get }
    var openingThrough: Int64? { get }
}

extension AccountOpening {
    func includesInOpening(day: String, seconds: Int64) -> Bool {
        if day != openingDay { return day < openingDay }
        return openingThrough.map { seconds <= $0 } ?? false
    }

    func includesInOpening(_ date: Date) -> Bool {
        includesInOpening(day: BusinessDay.local(date), seconds: Int64(date.timeIntervalSince1970.rounded(.down)))
    }
}

struct LedgerAccount: Identifiable, Sendable, AccountOpening {
    let id: String
    let name: String
    let kind: AccountKind
    let balanceFen: Int64
    let heldFen: Int64
    let openingDay: String
    var openingThrough: Int64?

    var availableToPayFen: Int64 { balanceFen > heldFen ? balanceFen - heldFen : 0 }
}

enum EntryKind: String, Sendable, CaseIterable {
    case expense, income, transfer, repayment, refund
    case loanDraw = "loan_draw"
    case loanOut = "loan_out"
    case collection

    var categories: [String] {
        switch self {
        case .expense: ["餐饮", "交通", "购物", "居住", "娱乐", "医疗", "学习", "其他"]
        case .income: ["工资", "奖金", "兼职", "其他"]
        case .transfer, .repayment, .refund, .loanDraw, .loanOut, .collection: []
        }
    }
}

struct EntryDraft: Equatable, Sendable {
    var kind: EntryKind
    var amountFen: Int64
    var accountID: String
    var destinationID: String?
    var channel: String?
    var memo: String?
    var category: String?
}

struct LedgerCategory: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
}

/// Even an uncategorized expense has a specific posting. A missing details row
/// and a row with a nil category have different undo and import semantics.
struct LedgerClassification: Equatable, Sendable {
    let postingID: String
    let categoryID: String?
    let operationID: String?
    let projectID: String?
    let locked: Bool
    let exists: Bool
    var agentAssigned = false
    var parentName: String?
    var parentID: String?
    var isSubcategory: Bool { parentName != nil }
    var archived = false
}

struct LedgerEntry: Identifiable, Sendable {
    struct WishLink: Sendable {
        let id: String
        let name: String
    }

    struct BillLink: Sendable {
        let id: String
        let name: String
        let dueOn: String
    }

    let id: String
    let draft: EntryDraft
    let accountName: String
    let destinationName: String?
    let occurredAt: Date
    let businessDay: String
    let reversedAt: Date?
    let statementID: String?
    let linkedBill: BillLink?
    let originalExpenseID: String?
    let refundedFen: Int64
    let historical: Bool
    var linkedWish: WishLink?
    var savingsLinkedFen: Int64 = 0
    var classification: LedgerClassification?
    var settlesFund = false
    var hasPendingRefund = false
    var financing: FinancingMovement?
    var financedPlanID: String?
    var linkedIncome: BillLink?
    var splitID: String?
    var expenseParts: [ExpensePart] = []
    var mergeID: String?
    var mergeName: String?
    var recoveryID: String?
    var recoveryKind: ExpensePartKind?
    var canonicalMerchant: String?
    var createdFromStatement = false
    var hasSourceHistory = false
    var legacyOrigins: [LegacyOrigin] = []
    var canLinkIncome: Bool {
        kind == .income && !isReversed && !historical && linkedIncome == nil && !isExpenseRecovery
    }
    var fundLinked: Bool { settlesFund || hasPendingRefund }

    var unassignedTransferFen: Int64 {
        kind == .transfer && !isReversed && !historical ? max(0, amountFen - savingsLinkedFen) : 0
    }

    var kind: EntryKind { draft.kind }
    var amountFen: Int64 { draft.amountFen }
    var memo: String? { draft.memo }
    var channel: String? { draft.channel }
    var category: String? { draft.category }
    var reportingCategory: String? {
        (kind == .repayment || kind == .collection) && (financing?.costFen ?? 0) > 0 ? "利息及手续费" : category
    }
    var primaryCategory: String? { classification?.parentName ?? category }
    var isReversed: Bool { reversedAt != nil }

    /// Cash transfers and principal never contribute to spending or earnings.
    var expenseFen: Int64 {
        guard !isReversed else { return 0 }
        if kind == .expense { return personalFen }
        return kind == .repayment ? financing?.costFen ?? 0 : 0
    }

    var incomeFen: Int64 {
        guard !isReversed else { return 0 }
        if kind == .income { return isExpenseRecovery ? 0 : amountFen }
        return kind == .collection ? financing?.costFen ?? 0 : 0
    }

    var canEditCategory: Bool {
        !isReversed && splitID == nil && !isExpenseRecovery && (kind == .expense || kind == .income)
    }

    func canFullEdit(sources: [ImportEvidence], allowLegacyMetadata: Bool = false) -> Bool {
        !isReversed && !hasExpenseArrangement && (allowLegacyMetadata || legacyOrigins.isEmpty)
            && (kind == .expense || kind == .income || kind == .transfer)
            && refundedFen == 0
            && statementID == nil
            && financedPlanID == nil
            && linkedBill == nil
            && linkedIncome == nil
            && linkedWish == nil
            && savingsLinkedFen == 0
            && !fundLinked
            && sources.isEmpty
    }

    func canCompleteWish(priceFen: Int64) -> Bool {
        kind == .expense && amountFen == priceFen && !isReversed && !historical && refundedFen == 0 && splitID == nil
            && linkedBill == nil && linkedWish == nil
    }
}

struct LedgerSnapshot: Sendable {
    /// In-memory identity only. Results derived from an older read must not be shown after a refresh.
    let revision = UUID()
    let accounts: [LedgerAccount]
    let creditAccounts: [CreditAccount]
    let entries: [LedgerEntry]
    let cashFen: Int64?
    let todayExpenseFen: Int64
    let imports: ImportInbox
    let wishes: [Wish]
    let savings: SavingsBook
    let plan: CashPlan
    var expenseCategories: [LedgerCategory] = []
    var incomeCategories: [LedgerCategory] = []
    var legacyBatches: [LegacyBatch] = []
    var balanceChecks: [BalanceCheck] = []
    var fundItems: [FundItem] = []
    var financingPlans: [FinancingPlan] = []
    var plannedIncomes: [PlannedIncome] = []
    var projects: [LedgerProject] = []
    var budgets: [SpendingBudget] = []
    var subscriptions: [Subscription] = []
    var merchants = MerchantBook()
    var batchCorrections: [BatchCorrectionReceipt] = []

    var loanDebtFen: Int64? {
        try? financingPlans.filter { !$0.kind.isCredit && !$0.kind.isReceivable }
            .reduce(0) { try sumFen($0, $1.remainingPrincipalFen) }
    }

    var receivableFen: Int64? {
        try? financingPlans.filter { $0.kind.isReceivable }.reduce(0) { try sumFen($0, $1.remainingPrincipalFen) }
    }

    var paidDepositFen: Int64? {
        try? fundItems.filter { $0.kind == .deposit && $0.isOpen }.reduce(0) { try sumFen($0, $1.amountFen) }
    }

    var isEmpty: Bool { accounts.isEmpty && creditAccounts.isEmpty }

    var cardCreditFen: Int64? {
        try? creditAccounts.reduce(0) { try sumFen($0, $1.creditBalanceFen) }
    }

    /// Card credit is an asset, but is not cash available to pay another card.
    var netFundsFen: Int64? {
        guard let cashFen, let creditDebtFen, let cardCreditFen, let paidDepositFen, let receivableFen,
            let loanDebtFen
        else { return nil }
        let (net, overflow) = cashFen.addingReportingOverflow(cardCreditFen - creditDebtFen)
        let (total, excess) = net.addingReportingOverflow(paidDepositFen)
        guard let outstandingClaimsFen else { return nil }
        let (assets, outOfRange) = total.addingReportingOverflow(receivableFen - loanDebtFen)
        let (netAssets, tooLarge) = assets.addingReportingOverflow(outstandingClaimsFen)
        return overflow || excess || outOfRange || tooLarge ? nil : netAssets
    }

    /// Only estimates depend on a valid planning schedule. Confirmed statements
    /// remain actionable even when a separate obligation cannot be projected.
    var nextCreditPayment: CreditDue? {
        let confirmed = creditAccounts.compactMap { card -> CreditDue? in
            guard let bill = card.nextUnpaid else { return nil }
            return CreditDue(
                id: "statement.\(bill.id)", name: card.name, dueOn: bill.dueOn,
                payerID: card.payFromID, amountFen: bill.remainingFen, estimated: false,
                creditID: card.id, statementID: bill.id)
        }.min { ($0.dueOn, $0.id) < ($1.dueOn, $1.id) }

        guard plan.issue == nil else { return confirmed }
        let ids = Set(creditAccounts.map(\.id))
        let estimate = plan.payments.filter { $0.estimated && ids.contains($0.creditID) }
            .min { ($0.dueOn, $0.id) < ($1.dueOn, $1.id) }
        guard let estimate else { return confirmed }
        if let confirmed, confirmed.dueOn <= estimate.dueOn { return confirmed }
        return estimate
    }

    var creditDebtFen: Int64? {
        var sum: Int64 = 0
        for card in creditAccounts {
            let (next, overflow) = sum.addingReportingOverflow(card.outstandingFen)
            guard !overflow else { return nil }
            sum = next
        }
        return sum
    }
}

enum LedgerError: Error {
    case busy
    case invalidAmount, invalidName, duplicateName, invalidAccount, invalidTransfer
    case beforeOpening, invalidDate, alreadyReversed, unknownEntry, mismatchedRetry, inconsistentData, dependentRefund
}

enum BusinessDay {
    static func local(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let value = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", value.year ?? 0, value.month ?? 0, value.day ?? 0)
    }
}
