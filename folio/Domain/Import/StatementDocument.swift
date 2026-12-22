import Foundation

enum StatementSource: String, CaseIterable, Codable, Sendable {
    case alipay, wechat, unionPay, bank

    var name: String {
        switch self {
        case .alipay: "支付宝"
        case .wechat: "微信支付"
        case .unionPay: "云闪付"
        case .bank: "银行"
        }
    }
}

enum EvidenceKind: String, Sendable {
    case payment, debit, credit, transfer, refund, repayment, other

    var ordinary: EntryKind? {
        switch self {
        case .payment, .debit: .expense
        case .credit: .income
        default: nil
        }
    }
}

enum ImportReason: String, Codable, Sendable {
    case missingAccount, beforeOpening, future, uncertainDate, unclearStatus, missingID, conflict
    case candidate, transfer, repayment, refund, refundNotice, unclearFlow, overLimit, bill, manual, reversed
    case loanDraw, loanOut, loanCollection, loanRepayment
    case imageCheck, imageLimit, imageAccount
    case postingMerchant, postingScope, postingDate, postingSingle, postingDaily, postingMonthly
    case noticeConflict, noticeReversed, noticePartner

    var title: String {
        switch self {
        case .missingAccount: "确认收付款账户"
        case .beforeOpening: "已在账户开账范围内"
        case .future: "交易时间在未来"
        case .uncertainDate: "只有日期，缺少时间"
        case .unclearStatus: "核实是否已到账"
        case .missingID: "缺少可靠流水号"
        case .conflict: "同一流水号内容不同"
        case .candidate: "可能已记账"
        case .transfer: "核对转入和转出账户"
        case .repayment: "核对还款账单"
        case .loanDraw: "核对贷款放款或个人借入"
        case .loanOut: "核对个人借出"
        case .loanCollection: "核对借款收回"
        case .loanRepayment: "核对借款还本付息"
        case .refund: "核对原消费"
        case .refundNotice: "原交易有退款标记"
        case .unclearFlow: "核对收支类型"
        case .overLimit: "超出可用额度"
        case .bill: "有同额待付"
        case .manual: "已留待核对"
        case .reversed: "原关联已解除"
        case .imageCheck: "凭证信息需要核对"
        case .imageLimit: "超出本次自动入账额度"
        case .imageAccount: "该账户未获本次入账授权"
        case .postingMerchant: "首次遇到该商户，请核对"
        case .postingScope: "超出自动入账授权范围"
        case .postingDate: "交易时间不在授权范围内"
        case .postingSingle: "超出自动入账单笔上限"
        case .postingDaily: "超出今日自动入账额度"
        case .postingMonthly: "超出本月自动入账额度"
        case .noticeConflict: "与支付通知不一致"
        case .noticeReversed: "通知入账已撤销"
        case .noticePartner: "缺少另一来源的有效凭证"
        }
    }

    var financingKind: EntryKind? {
        switch self {
        case .loanDraw: .loanDraw
        case .loanOut: .loanOut
        case .loanCollection: .collection
        case .loanRepayment: .repayment
        default: nil
        }
    }

    /// Only explicit transaction descriptions qualify. Debit/credit column labels and a person's name do not.
    static func financing(in text: String, flow: StatementLine.Direction?, exact: Bool = false) -> ImportReason? {
        func matches(_ pattern: Regex<Substring>) -> Bool {
            exact ? text.wholeMatch(of: pattern) != nil : text.contains(pattern)
        }
        if matches(/收回(?:借款|本金|本息)|(?:贷款)?(?:本金|借款|本息)(?:收回|回收)|收到还款|贷款回收/) {
            return flow == .outgoing ? .loanRepayment : .loanCollection
        }
        if matches(/(?:贷款|借款|借呗|微粒贷|消费贷)(?:自动)?(?:还款|扣款|结清)|还本付息|(?:偿还|归还)(?:贷款|本金)|还贷|贷款归还/) {
            return .loanRepayment
        }
        if matches(/(?:偿还|归还)借款|借款归还|个人还款/) {
            return flow == .incoming ? .loanCollection : .loanRepayment
        }
        if matches(/(?:个人)?(?:借出|出借)|借款支出/) { return .loanOut }
        if matches(/(?:贷款|借呗|微粒贷|消费贷)放款|(?:^|\s)放款|贷款发放|(?:贷款|借款|借呗|微粒贷|消费贷)(?:到账|入账)|(?:个人)?借入/) {
            return .loanDraw
        }
        if matches(/个人借款|(?:^|\s)借款(?=\s|$)/) { return flow == .outgoing ? .loanOut : .loanDraw }
        return nil
    }
}

struct StatementLine: Identifiable, Equatable, Sendable {
    enum Direction: String, Sendable {
        case incoming = "in"
        case outgoing = "out"
    }

    let id: String
    var row: Int
    let kind: EvidenceKind
    let direction: Direction?
    let amountFen: Int64
    let date: Date
    let dateOnly: Bool
    let merchant: String
    let method: String
    let category: String?
    /// Hash of a platform transaction number. Merchant order numbers do not establish identity.
    let externalID: String?
    let reason: ImportReason?
    // Item descriptions and masked or truncated names cannot establish an exact merchant.
    var identifiedMerchant = false
    // Preview only. A trade or product hint can stand on its own without the merchant name.
    var transactionCategory: String?
    // Only an explicitly successful return from the statement reader can settle a request.
    var confirmedRefund = false

    var day: String { BusinessDay.local(date) }
    var seconds: Int64 { Int64(date.timeIntervalSince1970) }
}

struct StatementDocument: Sendable {
    struct Skipped: Identifiable, Sendable {
        let row: Int
        let reason: String
        var id: Int { row }
    }

    let source: StatementSource
    let scope: String
    let lines: [StatementLine]
    let skipped: [Skipped]
    // A range explicitly declared by the export, independent of its first and last transaction.
    var declaredPeriod: ReconciliationPeriod?
    var fromImage = false
    var methods: [String] { Set(lines.map(\.method)).sorted() }
}

enum ImportError: LocalizedError, Equatable {
    case possibleReturn, unsupported, size, access, header, source, empty, stale, noChanges, invalidChoice, conflict,
        invalidAmount
    var errorDescription: String? {
        switch self {
        case .possibleReturn: "同一账户已有相近的同额入账。请先核对，若已记成收入，请撤销该笔收入后再登记退款。"
        case .unsupported: "请选择 CSV、TSV 或 XLSX 账单。ZIP 压缩包请在批量对账中打开。"
        case .size: "请按较短的时间段导出，每份不超过 16 MB、10,000 笔。"
        case .access: "无法读取所选文件，请检查文件是否已下载并重新选择。"
        case .header: "没有识别到账单表头，请检查交易时间、金额、收支和商户列。"
        case .source: "文件与所选来源不符，请重新选择账单来源。"
        case .empty: "没有找到交易明细，请检查导出日期范围。"
        case .stale: "账本已有变化，请返回重新核对后再试。"
        case .noChanges: "没有需要新增或核对的记录。"
        case .invalidChoice: "请核对交易类型、账户、金额及关联的账单。"
        case .conflict: "原始流水有冲突，请核对原账单，不能直接重复入账。"
        case .invalidAmount: "金额合计超出可处理范围，请缩短导出时间范围。"
        }
    }
}
