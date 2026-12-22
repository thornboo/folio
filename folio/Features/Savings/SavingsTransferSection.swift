import SwiftUI

/// The transaction detail uses the same confirmation form and command as the savings tab.
struct SavingsTransferSection: View {
    let entry: LedgerEntry
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let onOpenSavings: (String?) -> Void
    @State private var selected: Selection?

    private struct Selection: Identifiable {
        let goal: SavingsGoal
        let mode: SavingsMoneyEditor.Mode
        var id: String { goal.id + mode.rawValue }
    }

    private func link(_ goal: SavingsGoal) -> SavingsEvent? {
        goal.events.first { !$0.isUndone && $0.transferID == entry.id }
    }

    private var options: [SavingsGoal] {
        snapshot.savings.goals.filter { link($0) == nil }
    }

    var body: some View {
        if !hidden || entry.savingsLinkedFen > 0 {
            FolioCard {
                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                    ForEach(snapshot.savings.goals) { goal in
                        if let event = link(goal) {
                            Button {
                                onOpenSavings(goal.id)
                            } label: {
                                FolioLedgerLine(symbol: "banknote", tint: FolioTheme.transfer, disclosure: true) {
                                    Text(goal.draft.name).font(FolioFont.headline)
                                    Text(event.kind == .withdraw ? "转回取出" : "已关联转账")
                                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                                } value: {
                                    FolioLedgerAmount(hidden ? "••••" : Yuan.format(event.amountFen))
                                        .font(FolioFont.amount).foregroundStyle(FolioTheme.transfer)
                                        .accessibilityLabel(hidden ? "金额已隐藏" : Yuan.format(event.amountFen))
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("detail.savings.\(goal.draft.name)")
                            if !hidden {
                                Text(description(of: event)).font(FolioFont.caption)
                                    .foregroundStyle(FolioTheme.secondaryText).monospacedDigit().privacySensitive()
                            }
                            FolioDivider(inset: 0)
                        }
                    }
                    if entry.savingsLinkedFen > 0 {
                        if !hidden && entry.unassignedTransferFen > 0 {
                            LabeledContent("保留普通转账", value: Yuan.format(entry.unassignedTransferFen))
                                .monospacedDigit().privacySensitive().accessibilityIdentifier("detail.ordinaryTransfer")
                        }
                        Text("编辑或撤销这笔转账前，请先到储蓄目标中解除关联。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                    if !hidden && entry.unassignedTransferFen > 0 {
                        if snapshot.savings.goals.isEmpty {
                            Button { onOpenSavings(nil) } label: {
                                Label("新建储蓄目标", systemImage: "plus").frame(minHeight: FolioLayout.minHit)
                            }
                            .accessibilityIdentifier("detail.newSavings")
                        } else if !options.isEmpty {
                            Menu {
                                ForEach(options) { goal in
                                    Button("存入「\(goal.draft.name)」") {
                                        selected = Selection(goal: goal, mode: .transfer)
                                    }
                                    if goal.positions[entry.draft.accountID] != nil {
                                        Button("从「\(goal.draft.name)」取出") {
                                            selected = Selection(goal: goal, mode: .withdraw)
                                        }
                                    }
                                }
                            } label: {
                                Label("关联储蓄", systemImage: "banknote")
                                    .frame(minHeight: FolioLayout.minHit)
                            }
                            .accessibilityIdentifier("detail.linkSavings")
                        }
                    }
                }
                .font(FolioFont.detail.weight(.medium))
                .tint(FolioTheme.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .sheet(item: $selected) { selection in
                AmountVisibilityGate {
                    SavingsMoneyEditor(goal: selection.goal, snapshot: snapshot, mode: selection.mode, entry: entry)
                }
            }
        }
    }

    private func description(of event: SavingsEvent) -> String {
        if event.kind == .withdraw { return "转回取出，可支配金额增加 \(Yuan.format(event.amountFen))。" }
        if event.changeFen == 0 { return "已有预留转存，可支配金额不变。" }
        if event.movedFen == 0 { return "本次新增储蓄 \(Yuan.format(event.changeFen))。" }
        return "已有预留转存 \(Yuan.format(event.movedFen))，新增储蓄 \(Yuan.format(event.changeFen))。"
    }
}
