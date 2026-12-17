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
            }
        }
        .listRowBackground(FolioTheme.card)
    }
}

struct ModelResultView: View {
    let result: ModelResult
    let mode: ModelRequestMode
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
                    FolioCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(String(format: "%02d", index + 1))
                                    .foregroundStyle(FolioTheme.accent).monospacedDigit()
                                Text(choice.topic.label)
                                Spacer(minLength: 4)
                                Text("\(choice.count) 笔").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.headline)
                            if let local = localDetail(choice) {
                                Text(local).font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                                    .accessibilityIdentifier("models.local.\(choice.topic.rawValue)")
                            }
                            Text(choice.topic.detail).font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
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
        case .personal: "回到账单整理，按需核对原始记录。"
        }
    }

    /// Only this local view can join an anonymous choice back to an actual name or amount.
    private func localDetail(_ choice: ModelPrompt.Choice) -> String? {
        guard mode == .personal, case .ready(let snapshot, let report) = ledger.agent.state else { return nil }
        switch choice.topic {
        case .small: return "本机合计 \(Yuan.format(report.small.totalFen))"
        case .repeated:
            let groups = report.small.groups.filter { !$0.id.isEmpty && $0.entries.count == choice.count }
            guard groups.count == 1, let match = groups.first else { return nil }
            return "\(match.id) · \(Yuan.format(match.totalFen))"
        case .refund, .incoming, .duplicate, .review:
            guard choice.count == 1,
                let finding = report.findings.first(where: { $0.kind.modelTopic == choice.topic }),
                let event = snapshot.imports.pending.first(where: { $0.id == finding.eventID })
            else { return nil }
            return "\(event.line.merchant) · \(Yuan.format(event.line.amountFen))"
        }
    }
}
