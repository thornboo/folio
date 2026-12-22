import SwiftUI

struct ModelDisclosureRows: View {
    let prompt: ModelPrompt
    let mode: ModelRequestMode

    var body: some View {
        Section {
            if mode.isConnection {
                Label("仅发送固定的连接测试", systemImage: "checkmark.shield.fill")
                    .accessibilityIdentifier("models.checkNotice")
            } else {
                ForEach(prompt.choices) { choice in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(choice.topic == .repeated ? "匿名商户组" : choice.topic.label)
                            Spacer()
                            Text("\(choice.count) 笔").monospacedDigit()
                        }
                        HStack(spacing: 8) {
                            Text(verbatim: choice.id).monospaced()
                            if choice.window != nil { Text("近 30 天") }
                            if let band = choice.band { Text(band.label) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text(mode == .personal ? "发送内容" : "测试内容")
        } footer: {
            switch mode {
            case .connection: Text("仅检查认证与输出格式，不含任何账单。")
            case .example: Text("全部为虚构数据。服务收到的是临时编号、类型和统计信息。")
            case .personal: Text("每次使用新的临时编号。匿名组只显示重复消费笔数，金额档位仅用于两笔以上的小额消费合计。")
            case .analysis: Text("只分享选中的提醒类型和临时编号。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }
}

struct ModelResultView: View {
    let result: ModelResult
    let mode: ModelRequestMode
    let owner: UUID
    let open: (String) -> Void
    @Environment(LedgerSession.self) private var ledger

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    FolioIconBadge(
                        symbol: mode.isConnection ? "checkmark.circle.fill" : "sparkles",
                        color: mode.isConnection ? FolioTheme.positive : FolioTheme.accent, size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mode.isConnection ? "连接成功" : "建议优先查看")
                            .font(.title2.bold()).accessibilityIdentifier("models.success")
                        Text(caption).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(result.choices.enumerated()), id: \.element.id) { index, choice in
                    let focus = mode == .personal ? ledger.models.focus(for: choice.id, owner: owner, in: ledger) : nil
                    FolioCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(String(format: "%02d", index + 1))
                                    .foregroundStyle(FolioTheme.accent).monospacedDigit()
                                Text(choice.signal?.title ?? choice.topic.label)
                                Spacer(minLength: 4)
                                if choice.signal == nil {
                                    Text("\(choice.count) 笔").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .font(.headline)
                            if let focus, let local = localDetail(focus) {
                                Text(local).font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                                    .accessibilityIdentifier("models.local.\(choice.topic.rawValue)")
                            }
                            if let signal = choice.signal, let evidence = ledger.currentAnalysis?.evidence(for: signal)
                            {
                                Text(evidence).font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                                    .accessibilityIdentifier("models.local.\(signal.rawValue)")
                            }
                            Text(choice.signal?.action ?? choice.topic.detail).font(.subheadline).foregroundStyle(
                                .secondary
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            if focus != nil || (mode == .analysis && choice.signal != nil) {
                                FolioDivider(inset: 0)
                                Button {
                                    open(choice.id)
                                } label: {
                                    HStack {
                                        Text(action(for: choice)).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.footnote.bold())
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .foregroundStyle(FolioTheme.accent)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier(buttonID(choice, index: index))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !mode.isConnection {
                    Label("模型只选择优先顺序。说明与金额由 folio 在本机生成，账本没有改动。", systemImage: "lock.shield")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let usage = result.usage {
                    Text("服务商报告  ·  输入 \(usage.input) token  ·  输出 \(usage.output) token")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("服务商未返回可核实的 token 用量。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 640).padding(18).frame(maxWidth: .infinity)
        }
    }

    private var caption: String {
        switch mode {
        case .connection: "认证与返回格式已通过检查。没有发送账单。"
        case .example: "这是虚构示例，与个人账本无关。"
        case .personal: "点开核对原始记录，确认前不会改账。"
        case .analysis: "以下数字仅在本机显示。全部预警仍可在财务分析查看。"
        }
    }

    private func action(for choice: ModelPrompt.Choice) -> String {
        switch choice.topic {
        case .small, .repeated: "查看消费明细"
        case .financial: "查看\(choice.signal?.page.rawValue ?? "财务分析")"
        case .question: "查看本机答案"
        case .balance: "查看核对线索"
        case .refund: choice.count == 1 ? "核对退款" : "核对 \(choice.count) 笔退款"
        case .duplicate: choice.count == 1 ? "对照两份凭证" : "核对 \(choice.count) 笔疑似重复"
        case .review, .incoming: choice.count == 1 ? "查看原流水" : "逐笔核对"
        }
    }

    private func buttonID(_ choice: ModelPrompt.Choice, index: Int) -> String {
        if let signal = choice.signal { return "models.analysis.\(signal.rawValue)" }
        if choice.topic == .repeated {
            return "models.open.repeated.\(result.choices.prefix(index).count { $0.topic == .repeated })"
        }
        return "models.open.\(choice.topic.rawValue)"
    }

    private func localDetail(_ focus: AgentFocus) -> String? {
        switch focus.selection {
        case .spending(let merchant, _, let total):
            return merchant.map { "\($0) · \(Yuan.format(total))" } ?? "本机合计 \(Yuan.format(total))"
        case .evidence:
            guard let item = focus.single, case .ready(let snapshot, _) = ledger.agent.state,
                let event = snapshot.imports.pending.first(where: { $0.id == item.eventID })
            else { return nil }
            return "\(event.line.merchant) · \(Yuan.format(event.line.amountFen))"
        }
    }
}
