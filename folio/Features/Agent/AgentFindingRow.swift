import SwiftUI

struct AgentReviewItem: Identifiable {
    let index: Int
    let event: ImportEvidence
    let kind: AgentFinding.Kind
    let original: LedgerEntry?
    var id: String { event.id }

    var finding: AgentFinding {
        AgentFinding(eventID: event.id, kind: kind, transactionID: original?.id)
    }

    var explanation: String {
        switch kind {
        case .refund:
            if let original {
                return "可能对应 \(original.businessDay) 的 \(Yuan.format(original.amountFen)) 消费，请先核实退款到账。"
            }
        case .link:
            if let original {
                return "与\(original.accountName)的同额支出时间接近，请核对是否为同一笔。"
            }
        case .ambiguous:
            return "有多笔记录可能相关，请逐笔核对。"
        case .possibleReturn:
            return "已有同额入账，请先排除重复退款。"
        case .review:
            break
        }
        if event.reason == .transfer, event.line.direction == .outgoing {
            return event.source == .wechat
                ? "请区分红包支出和自己账户间的转账。"
                : "确认钱是否转入了自己的另一个账户。"
        }
        return event.reason?.title ?? "核对这笔流水的用途"
    }

    var net: String? {
        guard kind == .refund, let original else { return nil }
        let remaining = original.amountFen - original.refundedFen
        guard event.line.amountFen <= remaining else { return nil }
        return "若确认这笔退款，净支出为 " + Yuan.format(remaining - event.line.amountFen)
    }
}

extension AgentReport {
    func reviewItems(in snapshot: LedgerSnapshot) -> [AgentReviewItem] {
        Self.reviewItems(findings, in: snapshot)
    }

    static func reviewItems(_ findings: [AgentFinding], in snapshot: LedgerSnapshot) -> [AgentReviewItem] {
        let events = Dictionary(uniqueKeysWithValues: snapshot.imports.pending.map { ($0.id, $0) })
        let targets = Set(findings.compactMap(\.transactionID))
        let originals = Dictionary(
            uniqueKeysWithValues: snapshot.entries.filter { targets.contains($0.id) }.map { ($0.id, $0) })
        // Put actionable matches first while preserving source order within each group.
        let ordered = findings.filter { $0.transactionID != nil } + findings.filter { $0.transactionID == nil }
        return ordered.enumerated().compactMap { index, finding in
            guard let event = events[finding.eventID] else { return nil }
            return AgentReviewItem(
                index: index, event: event, kind: finding.kind,
                original: finding.transactionID.flatMap { originals[$0] })
        }
    }
}

struct AgentFindingRow: View {
    let item: AgentReviewItem

    var body: some View {
        let event = item.event
        HStack(alignment: .top, spacing: 12) {
            FolioIconBadge(symbol: event.line.symbol, color: FolioTheme.accent, size: 36)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(event.line.merchant).font(.body.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 4)
                    Text(Yuan.format(event.line.amountFen)).font(.headline).monospacedDigit()
                        .minimumScaleFactor(0.7).lineLimit(1).layoutPriority(1)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                Text(event.source.name + " · " + item.explanation)
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let net = item.net {
                    Text(net).font(.footnote.weight(.medium)).foregroundStyle(FolioTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .contentShape(Rectangle())
    }
}

struct AgentDemoEvidence: View {
    @Environment(\.dismiss) private var dismiss
    let item: AgentReviewItem

    var body: some View {
        NavigationStack {
            List {
                Section("虚构账单") {
                    LabeledContent("交易对方", value: item.event.line.merchant)
                    LabeledContent("金额", value: Yuan.format(item.event.line.amountFen))
                        .accessibilityIdentifier("agent.evidence.amount")
                    LabeledContent("来源", value: item.event.source.name)
                    LabeledContent("日期", value: item.event.line.day)
                    LabeledContent("支付方式", value: item.event.line.method)
                }
                Section {
                    Text(item.explanation)
                    if let original = item.original {
                        LabeledContent(original.title, value: Yuan.format(original.amountFen))
                    }
                    if let net = item.net {
                        Text(net).foregroundStyle(FolioTheme.accent).accessibilityIdentifier("agent.evidence.net")
                    }
                } header: {
                    Text("核对依据")
                } footer: {
                    Text("本次只演示核对过程，关闭后不会保存示例数据。")
                }
            }
            .navigationTitle("查看依据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("agent.evidence.done")
                }
            }
        }
        .privacySensitive()
    }
}
