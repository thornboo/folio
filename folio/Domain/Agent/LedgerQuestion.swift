import Foundation

/// A model may suggest one of these topics. Dates, filters, amounts and IDs stay local.
enum QuestionIntent: String, Sendable, CaseIterable, Encodable {
    case expenses, income, summary, largest, merchants, small, refunds, transfers, repayments
    case balance, available, due, debt, savings, wishes, pending, unclear

    nonisolated var title: String {
        switch self {
        case .expenses: "支出"
        case .income: "收入"
        case .summary: "收支结余"
        case .largest: "最大一笔消费"
        case .merchants: "商户排行"
        case .small: "小额消费"
        case .refunds: "退款到账"
        case .transfers: "转账"
        case .repayments: "已还款"
        case .balance: "账户余额"
        case .available: "可支配金额"
        case .due: "待付账单"
        case .debt: "欠款"
        case .savings: "储蓄进度"
        case .wishes: "心愿进度"
        case .pending: "待确认账单"
        case .unclear: "需要补充信息"
        }
    }

    var usesPeriod: Bool {
        switch self {
        case .expenses, .income, .summary, .largest, .merchants, .small, .refunds, .transfers, .repayments: true
        default: false
        }
    }
}

struct QuestionFilter: Equatable, Sendable {
    var accountID: String?
    var accountKind: AccountKind?
    var category: String?
    var channel: String?
    /// nil keeps the usual grouping, an empty array requests every channel.
    var byChannel: [String]?
    var keyword: String?
    /// Inclusive bounds on the amount actually counted, in fen.
    var minFen: Int64?
    var maxFen: Int64?

    var financingKind: FinancingKind? {
        switch accountKind {
        case .consumerLoan: .consumer
        case .personalPayable: .borrow
        case .receivable: .lend
        default: nil
        }
    }
}

/// Only inferred locally. A date-qualified obligation or a daily figure cannot
/// be replaced with the default full-period amount.
enum QuestionMeasure: Equatable, Sendable {
    case total, daily, perEntry, gap, todayDue, nextDue, overdue, billed, unbilled, dueThisWindow, dueThisMonth
    case monthlySaved, remaining, afterPurchase, dailyAfterPurchase, daysToPayday
    case outlook(OutlookQuestion)
    case budget(BudgetQuestion)

    var simulatesPurchase: Bool { self == .afterPurchase || self == .dailyAfterPurchase }
}

struct LedgerQuestion: Equatable, Sendable {
    var intent: QuestionIntent
    var period: QuestionPeriod?
    var comparison: QuestionPeriod?
    var filter = QuestionFilter()
    var wishID: String?
    var savingsID: String?
    var measure: QuestionMeasure = .total
    var creditDebtOnly = false
}

struct QuestionAnswer: Sendable {
    struct Row: Sendable {
        let label: String
        let value: String
        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    struct Evidence: Sendable, Identifiable {
        let title: String
        let entryIDs: [String]
        let intent: QuestionIntent
        var category: String?
        var id: String { title }
    }

    enum Destination: Sendable, Equatable {
        case forecast, plan, spending, wishlist
        case budgets, subscriptions
        case outlook(Int)
        case wish(String)
        case wishImpact(String)
        case savingsGoal(String)
        case credit(String)
        case imports
    }

    var title: String
    var amountFen: Int64?
    var summary: String
    var rows: [Row] = []
    var note: String?
    var evidence: [Evidence] = []
    var destination: Destination?
    var insight: String?
}

struct QuestionClarification: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
