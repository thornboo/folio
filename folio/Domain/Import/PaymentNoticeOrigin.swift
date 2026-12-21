import Foundation

/// The sending app owns the grant. A bank notification mentioning Alipay
/// doesn't authorize Alipay, and a grant for one bank never covers another.
enum PaymentNoticeOrigin: String, Codable, CaseIterable, Sendable {
    case alipay = "支付宝"
    case wechat = "微信支付"
    case unionPay = "云闪付"
    case cmb = "招商银行"
    case icbc = "工商银行"
    case ccb = "建设银行"
    case abc = "农业银行"
    case boc = "中国银行"
    case bocom = "交通银行"
    case psbc = "邮储银行"
    case pingan = "平安银行"
    case citic = "中信银行"
    case spdb = "浦发银行"
    case cib = "兴业银行"
    case cmbc = "民生银行"
    case ceb = "光大银行"
    case cgb = "广发银行"

    var provider: StatementSource {
        switch self {
        case .alipay: .alipay
        case .wechat: .wechat
        case .unionPay: .unionPay
        default: .bank
        }
    }

    static func resolve(app: String) -> Self? {
        guard app.utf8.count <= 80 else { return nil }
        switch app {
        case "微信": return .wechat
        case "银联云闪付": return .unionPay
        default: return Self(rawValue: NoticeFunding.issuer(app) ?? app)
        }
    }

    func owns(_ notice: PaymentNotice) -> Bool {
        guard notice.source == provider else { return false }
        guard provider == .bank else { return true }
        guard case .card(let issuer, _, _) = notice.funding else { return false }
        return issuer == rawValue
    }
}
