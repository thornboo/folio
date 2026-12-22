import SwiftUI

extension RemoteModelError {
    static func message(for error: Error) -> String {
        switch error as? RemoteModelError {
        case .duplicate: "已有相同地址、协议和模型的服务。如需更换密钥，请编辑原配置。"
        case .profileLimit: "最多保存 8 个服务，请先移除不用的配置。"
        case .invalidAddress: "请填写 HTTPS 地址。不要包含账号、密码、查询参数或与协议不符的路径。"
        case .invalidModel: "请确认模型名称，没有空格、查询参数或多余的路径。"
        case .invalidKey: "请填写这个服务的 API Key，不含空格或换行。"
        case .credentials: "服务拒绝了凭据。请检查 API Key 和模型访问权限。"
        case .notFound: "没有找到接口或模型。请检查实际请求地址、协议和模型名称。"
        case .quota: "服务请求过多或额度不足。请检查服务商的用量。"
        case .unavailable: "模型服务暂时不可用。可以继续在本机核对。"
        case .timeout: "等待响应超时。服务可能已经收到请求，folio 没有重试。"
        case .redirect: "服务尝试跳转到其他地址，已拦截。请改用最终的 HTTPS 地址。"
        case .tooLarge: "服务返回的内容超过安全上限，已丢弃。"
        case .rejectedRequest: "服务拒绝了请求。请检查模型支持的输入类型和请求大小。"
        case .invalidReply: "没有收到符合要求的完整结果。请检查协议和模型的 JSON 输出支持。"
        case .refused: "模型未返回可用的建议。你仍可继续本机整理。"
        case .cancelled: "请求已取消。此前发出的内容可能已送达。"
        case .privacy: "尚未允许这次分享。请检查账本和分享范围。"
        case .offline: "网络不可用。本机整理不受影响。"
        case .limit: "本月的请求次数已用完。可在「AI 与隐私」中调整。"
        case .busy: "上一次请求尚未结束，请稍后重新预览。"
        case .storage: "无法读取或更新本机钥匙串。请解锁设备后重试。"
        case .changed: "账本、隐私设置或预览已变化，请重新核对。"
        case nil: FolioIssue.model.message(error)
        }
    }
}

extension ModelTopic {
    var label: String {
        switch self {
        case .refund: "核实退款到账"
        case .duplicate: "核对疑似重复扣款"
        case .incoming: "排查同额入账"
        case .review: "确认流水用途"
        case .small: "检查小额消费"
        case .repeated: "留意高频消费"
        case .financial: "财务提醒"
        case .question: "财务问答"
        case .balance: "余额核对"
        }
    }

    var detail: String {
        switch self {
        case .refund: "对照原消费和入账账户。核实钱已退回，再记录退款。"
        case .duplicate: "查看支付平台和银行的两份记录。同一笔消费只需关联来源。"
        case .incoming: "有金额相同的入账，先确认是否已经记过这笔退款。"
        case .review: "逐笔核实交易方向和用途，尤其留意自己账户之间的转账。"
        case .small: "查看小额消费合计，再比较哪些消费出现得最频繁。"
        case .repeated: "这一组消费多次出现，可以对照账单检查是否符合预期。"
        case .financial: "回到财务分析查看完整测算。"
        case .question: "回到问答页查看本机计算结果。"
        case .balance: "回到余额核对查看本机依据。"
        }
    }
}

extension SpendingBand {
    var label: String {
        switch self {
        case .low: "低于 30 元"
        case .medium: "30 元至不足 100 元"
        case .high: "100 元及以上"
        }
    }
}

struct ModelDestinationLabel: View {
    let profile: ModelProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: profile.endpoint.model)
                .font(.headline).foregroundStyle(.primary)
            Text(verbatim: profile.endpoint.url.absoluteString)
                .font(.footnote.monospaced()).foregroundStyle(.secondary)
            Text(profile.endpoint.wire.name)
                .font(.footnote.weight(.medium)).foregroundStyle(FolioTheme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}

/// The same switches control the persistent ceiling and the subset for one call.
struct ModelFieldToggles: View {
    let allowed: ModelFields
    let selected: ModelFields
    let onChange: (ModelFields) -> Void

    var body: some View {
        Label("核对类型与笔数", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.secondary).accessibilityValue("必需")
        toggle(.window, title: "相对时间范围", id: "window")
        toggle(.groups, title: "匿名商户分组", id: "groups")
        toggle(.band, title: "小额合计的金额档位", id: "band")
    }

    @ViewBuilder
    private func toggle(_ field: ModelFields, title: String, id: String) -> some View {
        if allowed.contains(field) {
            Toggle(
                title,
                isOn: Binding(
                    get: { selected.contains(field) },
                    set: { enabled in onChange(enabled ? selected.union(field) : selected.subtracting(field)) }
                )
            )
            .accessibilityIdentifier("models.field.\(id)")
        }
    }
}
