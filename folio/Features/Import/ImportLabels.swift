import SwiftUI

extension StatementLine {
    var symbol: String {
        switch kind {
        case .payment, .debit: "creditcard"
        case .credit: "arrow.down.left.circle"
        case .transfer: "arrow.left.arrow.right"
        case .repayment: "creditcard.fill"
        case .refund: "arrow.uturn.left.circle"
        case .other: "questionmark.circle"
        }
    }

    var timeLabel: String {
        if dateOnly { return day }
        let style = Date.FormatStyle(date: .numeric, time: .standard, locale: Locale(identifier: "zh_CN"))
        return date.formatted(style)
    }

    var shortDay: String { String(day.dropFirst(5)).replacingOccurrences(of: "-", with: "/") }

    var compactTime: String {
        if dateOnly { return shortDay }
        let time = date.formatted(
            Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "zh_CN")))
        return shortDay + " " + time
    }

    var flowTitle: String {
        switch direction {
        case .incoming: "收入"
        case .outgoing: "支出"
        case nil: "方向待确认"
        }
    }
}

extension ImportProposal {
    var label: String {
        switch decision {
        case .post: settlement != nil ? "核销" : (historical ? "补历史" : "入账")
        case .review: "待确认"
        case .match: settlement != nil ? "关联并核销" : (settlesNotice ? "核销通知" : "关联已有")
        case .duplicate: "重复"
        case .excluded: "跳过"
        }
    }

    var detail: String {
        switch decision {
        case .post:
            if let settlement {
                switch settlement.kind {
                case .refund: return "退款已到账，将按本次金额冲减原消费并更新退款进度。"
                case .income: return "确认收入到账，结束这笔待入账跟踪。"
                default: return "将释放原占用 \(Yuan.format(settlement.releasedFen))，仅按正式金额记一笔支出。"
                }
            }
            if historical { return "开账前的收支，仅补历史记录，当前余额不变。" }
            return "确认后将新增一笔\(line.kind.ordinary?.title ?? "账单")。"
        case .review(let reason): return reason.title
        case .match:
            if settlement != nil { return "核销资金跟踪并关联已有流水，不再新增收支。" }
            return settlesNotice ? "已通过支付通知入账，仅关联正式账单，余额不变。" : "与已有账单关联，不重复计算收支。"
        case .duplicate: return "已在账本或当前文件中找到同一条流水。"
        case .excluded: return "这条流水不会写入本次导入记录。"
        }
    }

    var tint: Color {
        switch decision {
        case .post, .match: .blue
        case .review: .orange
        case .duplicate, .excluded: .secondary
        }
    }
}

struct SourceLinkRow: View {
    let source: ImportEvidence
    let hidden: Bool
    let unlink: () -> Void
    @State private var confirming = false

    private var title: String {
        if source.notice != nil { return source.source.name + "与银行通知" }
        if source.settlesNotice { return source.source.name + "正式账单 · 已核销" }
        return source.source.name
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.medium)
                Text(source.line.method + " · " + source.line.timeLabel)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("解除") { confirming = true }
                .buttonStyle(.borderless).disabled(hidden)
                .accessibilityIdentifier("detail.unlinkSource.\(source.source.rawValue)")
                .confirmationDialog("解除与\(title)的关联？", isPresented: $confirming, titleVisibility: .visible) {
                    Button("确认解除") { unlink() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("保留这笔账单和当前余额。该条流水将回到待确认，方便重新关联。")
                }
        }
    }
}
