import SwiftUI

extension Date {
    var ledgerTime: String {
        formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
    }
}

extension AccountKind {
    static let cashKinds: [Self] = [.bank, .wallet, .cash, .cashFund]

    var title: String {
        switch self {
        case .bank: "银行卡"
        case .wallet: "数字钱包"
        case .cash: "现金"
        case .cashFund: "余额类资金"
        case .storedValue: "储值卡"
        case .receivable: "应收款"
        case .creditCard: "信用卡"
        case .payLater: "花呗"
        case .personalPayable: "应付款"
        case .consumerLoan: "消费贷"
        case .income: "收入"
        case .expense: "支出"
        case .equity: "期初权益"
        case .suspense: "暂挂"
        }
    }

    var symbol: String {
        switch self {
        case .bank: "creditcard"
        case .wallet: "wallet.bifold"
        case .cash: "banknote"
        case .cashFund: "building.columns"
        case .creditCard: "creditcard.fill"
        case .payLater: "bag.fill"
        default: "tray"
        }
    }
}

extension EntryKind {
    var title: String {
        switch self {
        case .expense: "支出"
        case .income: "收入"
        case .transfer: "转账"
        case .repayment: "还款"
        case .refund: "退款"
        case .loanDraw: "借入"
        case .loanOut: "借出"
        case .collection: "收回借款"
        }
    }

    var movementSymbol: String? {
        switch self {
        case .transfer: "arrow.left.arrow.right"
        case .repayment: "creditcard.fill"
        case .loanDraw: "arrow.down.left.circle.fill"
        case .loanOut: "arrow.up.right.circle.fill"
        case .collection: "arrow.down.to.line.circle.fill"
        default: nil
        }
    }
}

extension LedgerEntry {
    var title: String {
        if financing != nil && memo == destinationName { return kind.title }
        if let recoveryKind { return recoveryKind == .advance ? "收回代付" : "报销到账" }
        return canonicalMerchant ?? memo ?? category ?? kind.title
    }

    func matchesLedgerSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        func matches(_ text: String?) -> Bool { text?.localizedCaseInsensitiveContains(query) == true }

        // Avoid building arrays and searching the same imported text on every keystroke.
        let name = title
        if matches(name) || matches(subtitle) { return true }
        let group = reportingCategory
        if matches(group) || matches(kind.title) || matches(channel) || matches(financing?.kind.title)
            || (memo != name && matches(memo)) || matches(mergeName)
        {
            return true
        }
        for source in legacyOrigins {
            if matches(source.provider.title) || matches(source.book) || matches(source.account)
                || matches(source.project) || (source.category != group && matches(source.category))
                || (source.merchant != name && matches(source.merchant))
                || (source.memo != memo && matches(source.memo))
                || source.tags.contains(where: { matches($0) })
            {
                return true
            }
        }
        return expenseParts.contains { matches($0.name) || matches($0.category?.path) || matches($0.project?.name) }
    }

    var localTimeLabel: String {
        occurredAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: Locale(identifier: "zh_CN")))
    }

    var symbol: String {
        if isReversed { return "arrow.uturn.backward.circle" }
        if let symbol = kind.movementSymbol { return symbol }
        if kind == .refund { return "arrow.uturn.left.circle" }
        if kind == .income { return "arrow.down.left.circle" }
        if title.contains("咖啡") || title.localizedCaseInsensitiveContains("coffee") { return "cup.and.saucer" }
        switch primaryCategory {
        case "餐饮": return "fork.knife"
        case "交通": return "tram"
        case "购物": return "bag"
        case "居住": return "house"
        case "娱乐": return "gamecontroller"
        case "医疗": return "cross.case"
        case "学习": return "book"
        default: return "receipt"
        }
    }

    var subtitle: String {
        if let destinationName {
            if kind == .loanDraw || kind == .collection { return "\(destinationName) → \(accountName)" }
            return "\(accountName) → \(destinationName)"
        }
        guard let channel else { return accountName }
        return "\(channel) · \(accountName)"
    }

    var accountingNote: String? {
        switch kind {
        case .income where isExpenseRecovery: "回款不计收入"
        case .expense where splitID != nil: "已拆分"
        case .repayment where expenseFen > 0: "仅息费计入支出"
        case .collection where incomeFen > 0: "仅息费计入收入"
        case .transfer, .repayment, .loanDraw, .loanOut, .collection: "不计收支"
        default: nil
        }
    }

    func amount(hidden: Bool) -> String {
        if hidden { return "••••" }
        let sign =
            switch kind {
            case .expense, .loanOut: "−"
            case .income, .refund, .loanDraw, .collection: "+"
            case .repayment: financing == nil ? "" : "−"
            case .transfer: ""
            }
        return sign + Yuan.format(amountFen)
    }
}

extension LedgerError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .busy: "有一笔操作正在保存，请稍后核对账本。"
        case .invalidName: "请输入账户名称。"
        case .invalidAmount: "请检查金额，最多可填写两位小数。"
        case .duplicateName: "这个账户名称已存在，请换一个名称。"
        case .invalidAccount: "请选择有效的现金账户。"
        case .invalidTransfer: "转出和转入需要选择不同账户。"
        case .beforeOpening: "这笔交易在账户开账时或之前，请核对期初金额和交易时间。"
        case .invalidDate: "请检查时间，暂时无法记录未来的交易。"
        case .unknownEntry, .alreadyReversed: "这笔账单已撤销或无法撤销，请核对记录。"
        case .mismatchedRetry: "这次操作已经保存过，记录内容有变化。请返回账单核对。"
        case .dependentRefund: "这笔支出已有退款，请先撤销相关退款。"
        case .inconsistentData: "无法确认账本状态，请重新打开账本。"
        }
    }
}

extension CreditError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidSchedule: "请检查账单日和还款日。"
        case .invalidLimit: "额度需大于零，且不能低于当前欠款。"
        case .overLimit: "这笔消费超过了记录的可用额度，请先核对额度和欠款。"
        case .invalidPayer: "请选择可用于还款的现金账户。"
        case .invalidStatementDates: "请核对日期。出账不能晚于今天，还款不能早于出账。"
        case .alreadyClosed: "请选择晚于上期账单日的日期。"
        case .noPurchases: "所选日期内没有可出账的项目。"
        case .statementMismatch: "实际账单金额与选中项目不一致，请核对遗漏、退款或费用。"
        case .statementUnavailable, .staleSelection: "账单已发生变化，请重新打开核对。"
        case .invalidRepayment: "请输入大于零且不超过本期剩余应还的金额。"
        case .invalidRefund: "请核对原消费和退款时间，退款金额不能超过剩余可退金额。"
        case .insufficientFunds: "还款账户的可用余额不足，请核对扣款账户和金额。"
        case .billedPurchase: "这笔消费已出账。请在对应账单中核对，符合条件时可先撤回出账。"
        case .statementInUse: "只能撤回从未记录还款的最新账单。"
        }
    }
}

extension PlanningError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidDate: "请检查计划日期，单次发薪日需要晚于今天。"
        case .invalidAmount: "请检查金额，最多可填写两位小数。"
        case .invalidBill: "请检查待付名称、金额和重复日期。"
        case .staleBill: "这笔待付已有变化，请返回资金计划重新核对。"
        case .duplicateRenewal: "已有同名、同额且同日的续费待付，请在资金计划里核对原记录。"
        case .planChanged: "可预留的金额或资金安排已变化，请重新试算。"
        case .unmatchedExpense: "请选择一笔金额相同、尚未撤销的支出。"
        case .linkedExpense: "这笔支出已关联其他待付，请先解除关联。"
        case .insufficientBalance: "所选账户可用余额不足，请核对付款账户。"
        case .missingSchedule: "有未还款项缺少还款日期，暂时无法计算。"
        case .inconsistentDebt: "欠款余额与还款计划不一致，请核对账单。"
        case .unavailable: "暂时无法计算，请核对账户、待付和预留金额。"
        }
    }
}

extension SavingsError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidAmount: "请填写大于零的金额。"
        case .invalidName: "请输入 1 至 80 个字的目标名称。"
        case .invalidDate: "请核对目标日期。"
        case .invalidPlan: "请设置每月固定金额，或填入 1 至 100 的整数百分比。"
        case .overTarget: "储蓄余额不能超过目标金额。请调整金额或提高目标。"
        case .insufficientRoom: "预留必要开支后，可分配的钱不够了。请核对资金计划。"
        case .insufficientBalance: "这个账户可用于储蓄的余额不足，请核对账户和已有预留。"
        case .overReserved: "取出金额超过了这个账户为当前目标存下的钱。"
        case .invalidTransfer: "这笔转账已失效、已关联或可关联金额不足，请重新选择。"
        case .allocationChanged: "原卡预留已变化，请重新核对转存和新增金额。"
        case .otherSavings: "转出账户还有其他目标的预留未转存，请先核对那些目标的存放账户。"
        case .stale: "储蓄目标已更新，请重新打开后核对。"
        case .linked: "转账已关联储蓄，请先在「规划」的「储蓄」中撤销关联。"
        case .dependent: "这笔钱已用于后续存取或超出目标，请先核对后续记录和目标金额。"
        }
    }
}

func messageForLedgerError(_ error: Error) -> String {
    if let error = error as? BudgetError { return error.localizedDescription }
    if let error = error as? ExpenseError { return error.localizedDescription }
    if let error = error as? MerchantError { return error.localizedDescription }
    if let error = error as? BatchCorrectionError { return error.localizedDescription }
    if let error = error as? LedgerProjectError { return error.localizedDescription }
    if let message = (error as? IncomePlanError)?.errorDescription { return message }
    if let message = (error as? FinancingError)?.errorDescription { return message }
    if let message = (error as? FundError)?.errorDescription { return message }
    if let message = (error as? BalanceCheckError)?.errorDescription { return message }
    if let message = (error as? SavingsError)?.errorDescription { return message }
    if let message = (error as? WishError)?.errorDescription { return message }
    if let message = (error as? ImportError)?.errorDescription { return message }
    if error is SpendingPlan.Failure { return "金额超出可计算范围，请核对计划设置。" }
    return (error as? PlanningError)?.errorDescription ?? (error as? CreditError)?.errorDescription
        ?? (error as? LedgerError)?.errorDescription
        ?? "请检查设备是否已解锁、存储空间是否充足，然后重试。"
}
