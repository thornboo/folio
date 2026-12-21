import Foundation

/// A notification is an unverified observation. No raw text, balance, full card
/// number or unhashed reference crosses from the reader into the ledger preview.
struct PaymentNotice: Codable, Equatable, Sendable {
    let source: StatementSource
    let channel: StatementSource?
    let event: ReceiptEvent
    let amountFen: Int64
    let merchant: String?
    let funding: NoticeFunding?
    let occurredAt: Date?
    let receivedAt: Date
    let externalID: String?

    var category: String? {
        merchant.flatMap { StatementValues.suggestedCategory(for: event.kind(in: source), text: $0) }
    }
}

enum NoticeFunding: Codable, Equatable, Sendable {
    case card(issuer: String, tail: String, kind: AccountKind?)
    case huabei, wechatBalance, alipayBalance, yuebao

    static func issuer(_ name: String) -> String? {
        switch name {
        case "中国建设银行", "建设银行", "建行": "建设银行"
        case "中国工商银行", "工商银行", "工行": "工商银行"
        case "中国农业银行", "农业银行", "农行": "农业银行"
        case "中国银行", "中行": "中国银行"
        case "招商银行", "招行": "招商银行"
        case "交通银行", "交行": "交通银行"
        case "中国邮政储蓄银行", "邮储银行", "邮储": "邮储银行"
        case "平安银行", "中信银行", "浦发银行", "兴业银行", "民生银行", "光大银行", "广发银行": name
        default: nil
        }
    }

    /// Require a named issuer and exactly four digits. A masked tail alone
    /// cannot tell two banks (or a credit card and a debit card) apart.
    static func parse(_ text: String, bank: String? = nil) -> Self? {
        let value = text.folding(options: .widthInsensitive, locale: nil).replacingOccurrences(of: " ", with: "")
        switch value {
        case "花呗": return .huabei
        case "零钱", "微信零钱": return .wechatBalance
        case "支付宝余额", "账户余额": return .alipayBalance
        case "余额宝": return .yuebao
        default: break
        }
        guard
            let parts = value.wholeMatch(
                of: #/([一-龥]{0,12}?)(储蓄卡|借记卡|信用卡|贷记卡|银行卡)?(?:尾号|尾号为|[*]{4}|[-·])?(?:\(([0-9]{4})\)|([0-9]{4}))/#
            )
        else { return nil }
        let name = parts.1.isEmpty ? bank : issuer(String(parts.1))
        guard let name, bank == nil || bank == name, let tail = parts.3 ?? parts.4 else { return nil }
        let kind: AccountKind? =
            switch parts.2 {
            case "储蓄卡", "借记卡": .bank
            case "信用卡", "贷记卡": .creditCard
            default: nil
            }
        return .card(issuer: name, tail: String(tail), kind: kind)
    }
}
