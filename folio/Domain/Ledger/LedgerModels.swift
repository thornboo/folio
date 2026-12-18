import Foundation

struct LedgerAccount: Identifiable, Sendable {
    let id: String
    let name: String
    let kind: AccountKind
    let balanceFen: Int64
    let heldFen: Int64
    let openingDay: String

    var availableToPayFen: Int64 { balanceFen > heldFen ? balanceFen - heldFen : 0 }
}

enum EntryKind: String, Sendable, CaseIterable {
    case expense, income, transfer, repayment, refund

    var categories: [String] {
        switch self {
        case .expense: ["餐饮", "交通", "购物", "居住", "娱乐", "医疗", "学习", "其他"]
        case .income: ["工资", "奖金", "兼职", "其他"]
        case .transfer, .repayment, .refund: []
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

    var unassignedTransferFen: Int64 {
        kind == .transfer && !isReversed && !historical ? max(0, amountFen - savingsLinkedFen) : 0
    }

    var kind: EntryKind { draft.kind }
    var amountFen: Int64 { draft.amountFen }
    var memo: String? { draft.memo }
    var channel: String? { draft.channel }
    var category: String? { draft.category }
    var primaryCategory: String? { classification?.parentName ?? category }
    var isReversed: Bool { reversedAt != nil }

    var canEditCategory: Bool {
        !isReversed && (kind == .expense || kind == .income)
    }

    func canFullEdit(sources: [ImportEvidence]) -> Bool {
        !isReversed
            && (kind == .expense || kind == .income || kind == .transfer)
            && refundedFen == 0
            && statementID == nil
            && linkedBill == nil
            && linkedWish == nil
            && savingsLinkedFen == 0
            && sources.isEmpty
    }

    func canCompleteWish(priceFen: Int64) -> Bool {
        kind == .expense && amountFen == priceFen && !isReversed && !historical && refundedFen == 0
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

    var isEmpty: Bool { accounts.isEmpty && creditAccounts.isEmpty }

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
