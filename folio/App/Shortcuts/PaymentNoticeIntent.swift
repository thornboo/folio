import AppIntents
import Foundation

extension PaymentNoticeOrigin: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "通知来源"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .alipay: "支付宝", .wechat: "微信支付", .unionPay: "云闪付",
        .cmb: "招商银行", .icbc: "工商银行", .ccb: "建设银行", .abc: "农业银行", .boc: "中国银行",
        .bocom: "交通银行", .psbc: "邮储银行", .pingan: "平安银行", .citic: "中信银行", .spdb: "浦发银行",
        .cib: "兴业银行", .cmbc: "民生银行", .ceb: "光大银行", .cgb: "广发银行",
    ]
}

/// An untrusted, write-only handoff. No Siri phrase, navigation, transaction
/// result, or dialog. Never request an unlock just to collect a payment hint.
struct ReceivePaymentNoticeIntent: AppIntent {
    static let title: LocalizedStringResource = "提交支付通知到 folio"
    static let description = IntentDescription("将指定 App 的支付通知在本机解析后送到收件箱。请先在 folio 单独允许该来源。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    static var openAppWhenRun: Bool { false }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "指定来源") var origin: PaymentNoticeOrigin
    @Parameter(title: "通知 App 名称") var appName: String
    @Parameter(title: "通知标题") var noticeTitle: String
    @Parameter(title: "通知副标题") var subtitle: String?
    @Parameter(title: "通知正文") var body: String
    @Parameter(title: "通知日期", kind: .dateTime) var deliveredAt: Date

    static var parameterSummary: some ParameterSummary {
        Summary("提交\(\.$origin)支付通知到 folio") {
            \.$appName
            \.$noticeTitle
            \.$subtitle
            \.$body
            \.$deliveredAt
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        do {
            try LedgerSession.live.receivePaymentNotice(
                from: origin, app: appName, title: noticeTitle, subtitle: subtitle ?? "",
                body: body, deliveredAt: deliveredAt)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Never return the message, account, permission state or a local path.
            throw ShortcutFailure.unavailable
        }
        return .result()
    }
}
