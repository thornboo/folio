import Foundation

/// A settings check, never a network probe or authority to send a receipt.
enum ReceiptAvailability: Equatable {
    case loading, unreadable, unconfigured, noLedger, noPermission, unsupported, imagesDisabled
    case insufficient(remaining: Int)
    case ready(ModelProfile)

    static func check(
        settings: ModelPreferences?, binding: UUID?, imageCount: Int
    ) -> Self {
        guard let settings else { return .unreadable }
        guard !settings.profiles.isEmpty else { return .unconfigured }
        guard let binding else { return .noLedger }
        guard let profile = settings.active(in: binding) else { return .noPermission }
        guard profile.endpoint.supportsReceiptImages else { return .unsupported }
        guard settings.permission?.allowsReceiptImages == true else { return .imagesDisabled }
        let remaining = settings.month.remainingRequests
        guard remaining >= max(1, imageCount) else { return .insufficient(remaining: remaining) }
        return .ready(profile)
    }

    var profile: ModelProfile? {
        if case .ready(let profile) = self { return profile }
        return nil
    }

    var guidance: String? {
        switch self {
        case .loading: "正在读取本机模型配置。"
        case .unreadable: "无法读取模型配置。请解锁设备后在「AI 与隐私」重试，或用本机识别。"
        case .unconfigured: "尚未添加模型服务。可用本机识别，或在「AI 与隐私」中添加支持图片的服务。"
        case .noLedger: "账本正在更新，请稍后再试。"
        case .noPermission: "已保存服务。请在「AI 与隐私」中选择服务并允许用于本账本，或用本机识别。"
        case .unsupported: "当前模型配置不支持图片。请更换模型，或用本机识别。"
        case .imagesDisabled: "图片分享未开启。请选择本机识别，或在当前模型中打开「允许发送账单图片」。"
        case .insufficient(remaining: 0): "本月的请求次数已用完。可改用本机识别，或在「AI 与隐私」调整上限。"
        case .insufficient(let remaining): "本月还可请求 \(remaining) 次，每张图片占一次。请减少图片数量或用本机识别。"
        case .ready: nil
        }
    }
}

/// The app knows its own grants, but cannot inspect the user's Shortcuts automations.
enum NoticeAvailability: Equatable {
    case unreadable, manualOnly, notAllowed, singleSide, bothSides

    static func check(sources: Set<PaymentNoticeOrigin>, failed: Bool, supportsTrigger: Bool) -> Self {
        guard !failed else { return .unreadable }
        guard supportsTrigger else { return .manualOnly }
        guard !sources.isEmpty else { return .notAllowed }
        let hasBank = sources.contains { $0.provider == .bank }
        let hasPlatform = sources.contains { $0.provider != .bank }
        return hasBank && hasPlatform ? .bothSides : .singleSide
    }

    var title: String {
        switch self {
        case .unreadable: "需检查"
        case .manualOnly: "需 iOS 27"
        case .notAllowed: "未开启"
        case .singleSide: "仅允许一侧来源"
        case .bothSides: "已允许双方来源"
        }
    }

    var guidance: String {
        switch self {
        case .unreadable: "无法读取接收设置。请先重新读取，或直接导入正式账单核对。"
        case .manualOnly: "通知自动化需要 iOS 27 或更高版本。当前可管理来源授权，记账请直接导入支付 App 或银行账单。"
        case .notAllowed: "先允许需要的来源，再到「快捷指令」配置通知自动化。也可直接导入账单。"
        case .singleSide: "还需允许对应的支付平台和银行，并分别在「快捷指令」中配置。只有单方通知时请核对正式账单。"
        case .bothSides: "来源已授权。请在「快捷指令」中确认两边的自动化，folio 无法检查是否已配置或保证通知送达。"
        }
    }
}

extension PaymentNoticeInbox {
    var availability: NoticeAvailability {
        let supported: Bool
        if #available(iOS 27.0, *) { supported = true } else { supported = false }
        return .check(sources: sources, failed: failed, supportsTrigger: supported)
    }
}
