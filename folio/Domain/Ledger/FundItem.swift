import Foundation

enum FundKind: String, CaseIterable, Sendable {
    case hold, preauthorization, deposit, expense, income, refund

    var title: String {
        switch self {
        case .hold: "资金冻结"
        case .preauthorization: "预授权"
        case .deposit: "已付押金"
        case .expense: "待结算消费"
        case .income: "待入账收入"
        case .refund: "原路退款"
        }
    }

    var reservesFunds: Bool { self == .hold || self == .preauthorization || self == .expense }

    var entryKind: EntryKind {
        switch self {
        case .income: .income
        case .refund: .refund
        default: .expense
        }
    }
}

enum FundAction: String, Sendable {
    case processing, released, failed, settled

    var title: String {
        switch self {
        case .processing: "处理中"
        case .released: "已解除"
        case .failed: "退款已关闭"
        case .settled: "已结算"
        }
    }
}

struct FundEvent: Identifiable, Equatable, Sendable {
    let id: String
    let action: FundAction
    let businessDay: String
    let amountFen: Int64
    let transactionID: String?
    let automatic: Bool
    let reversed: Bool
}

/// A reservation and its eventual journal entry describe the same movement.
/// Reversals keep the original evidence visible and remove only its contribution.
struct FundItem: Identifiable, Equatable, Sendable {
    let id: String
    let accountID: String
    let kind: FundKind
    let merchant: String
    let amountFen: Int64
    let startedAt: Date
    let businessDay: String
    let expectedOn: String?
    let expenseID: String?
    let billID: String?
    let billName: String?
    let provider: StatementSource?
    let orderHash: String?
    let events: [FundEvent]

    var isProcessing: Bool { events.contains { $0.action == .processing } }

    var settledFen: Int64 {
        events.reduce(0) { $1.reversed || $1.action != .settled ? $0 : $0 + $1.amountFen }
    }

    var isOpen: Bool {
        !events.contains { $0.action == .released || $0.action == .failed }
            && (kind == .refund ? settledFen < amountFen : settledFen == 0)
    }

    var remainingFen: Int64 { isOpen ? amountFen - settledFen : 0 }

    func accepts(_ amount: Int64) -> Bool {
        amount > 0 && amount <= remainingFen && (billID == nil || amount == amountFen)
    }

    var statusTitle: String {
        if events.contains(where: { $0.action == .released }) {
            switch kind {
            case .deposit: return "已全额退回"
            case .expense, .income: return "已取消"
            default: return "已解冻"
            }
        }
        if events.contains(where: { $0.action == .failed }) { return "退款已关闭" }
        if !isOpen {
            switch kind {
            case .refund: return "已退款"
            case .income: return "已到账"
            case .deposit: return settledFen == amountFen ? "已全额扣款" : "已扣款并退回余款"
            default: return "已结算"
            }
        }
        switch kind {
        case .hold, .preauthorization: return isProcessing ? "待结算" : "冻结中"
        case .deposit: return "待退押金"
        case .expense: return "待结算"
        case .income: return "待入账"
        case .refund:
            if settledFen > 0 { return "部分到账" }
            return isProcessing ? "退款处理中" : "已申请"
        }
    }

    func isOverdue(on day: String) -> Bool {
        isOpen && expectedOn.map { $0 < day } == true
    }
}

enum FundError: LocalizedError {
    case invalidItem, invalidTransition, invalidOrder, insufficientFunds, conflictingOrder
    case pendingRefund, linkedEntry, invalidSettlement

    var errorDescription: String? {
        switch self {
        case .invalidItem: "请核对账户、用途、金额和日期。"
        case .invalidTransition: "资金状态已变化，请刷新后再试。"
        case .invalidOrder: "请同时选择平台并填写完整的交易流水号，或将两项都留空。"
        case .insufficientFunds: "账户可用余额或额度不足，请核对已有占用。"
        case .conflictingOrder: "这笔流水已有记录，请核对已有账单和资金跟踪。"
        case .pendingRefund: "原消费还有退款在途，请先核对或关闭该退款。"
        case .linkedEntry: "这笔交易已关联资金跟踪，请先撤销原交易再处理。"
        case .invalidSettlement: "请核对结算金额、账户和发生日期，已关联的账单不能重复使用。"
        }
    }
}
