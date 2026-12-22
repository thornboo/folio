import SwiftUI

/// Preserve the exact membership of the answer. The general history page
/// applies different search filters and includes editing actions.
struct QuestionEvidenceView: View {
    let evidence: QuestionAnswer.Evidence
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    private var visible: Bool {
        !hidden && phase == .active && ledger.analysisKey?.revision == snapshot.revision
    }

    var body: some View {
        Group {
            if visible {
                let ids = Set(evidence.entryIDs)
                let entries = snapshot.entries.filter { ids.contains($0.id) && !$0.isReversed }
                if entries.count == ids.count {
                    List {
                        Section {
                            ForEach(entries) { entry in row(entry) }
                        } header: {
                            Text(verbatim: evidence.title).textCase(nil)
                                .accessibilityIdentifier("questions.evidence.title")
                        } footer: {
                            Text(
                                evidence.intent == .repayments
                                    ? "按每笔实际还款金额展示，包含本金、利息和手续费。"
                                    : "仅显示计入本次答案的流水。消费只计符合筛选条件的个人承担金额，已扣除关联退款。借贷只计实收实付的利息和手续费。")
                        }
                        .listRowBackground(FolioTheme.card)
                    }
                    .scrollContentBackground(.hidden)
                } else {
                    ContentUnavailableView("账本已变化，请重新提问", systemImage: "arrow.clockwise")
                }
            }
        }
        .folioCanvasBackground()
        .navigationTitle("核对明细")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }.accessibilityIdentifier("questions.evidence.close")
            }
            ToolbarItem(placement: .primaryAction) { CreditVisibilityButton(hidden: $hidden) }
        }
        .privacySensitive()
        .accessibilityHidden(!visible)
    }

    private func row(_ entry: LedgerEntry) -> some View {
        let amount = QuestionLedger.amount(for: entry, intent: evidence.intent, category: evidence.category)
        let merchant = QuestionLedger.merchant(for: entry, in: snapshot)
        let split = !entry.expenseParts.isEmpty
        let title = entry.financing?.kind.title ?? merchant ?? (split ? entry.memo ?? "拆分支出" : entry.title)
        let names =
            split
            ? entry.categoryTotals(primary: false, matching: evidence.category).keys.sorted().joined(separator: "、")
            : entry.reportingCategory
        let category = names == title || evidence.intent == .repayments ? nil : names
        let memo = entry.memo == title || entry.financing != nil ? nil : entry.memo
        let style = entry.categoryStyle
        return HStack(alignment: .top, spacing: 12) {
            FolioIconBadge(symbol: style.symbol, color: style.color, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent {
                    Text(Yuan.format(amount)).monospacedDigit().foregroundStyle(entry.amountColor)
                } label: {
                    Text(verbatim: title)
                }
                .font(.subheadline.weight(.semibold))
                Text([entry.businessDay, entry.kind.title, category].compactMap { $0 }.joined(separator: " · "))
                if entry.financing == nil { Text(verbatim: entry.subtitle) }
                if let channel = QuestionLedger.paymentChannel(entry, in: snapshot), channel != entry.channel {
                    Text(verbatim: "统计渠道 · \(channel)")
                }
                if let memo { Text(verbatim: memo) }
                if entry.kind == .expense && entry.refundedFen > 0 {
                    Text("原价 \(Yuan.format(entry.amountFen)) · 已退 \(Yuan.format(entry.refundedFen))")
                }
                if entry.historical { Text("历史流水 · 未影响当前余额") }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 4)
    }
}
