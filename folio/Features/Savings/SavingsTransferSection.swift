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
            FolioCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(snapshot.savings.goals) { goal in
                        if let event = link(goal) {
                            Button {
                                onOpenSavings(goal.id)
                            } label: {
                                HStack {
                                    Label(goal.draft.name, systemImage: "banknote")
                                    Spacer()
                                    Text(hidden ? "••••" : Yuan.format(event.amountFen))
                                        .monospacedDigit().privacySensitive()
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                            }
                            .accessibilityIdentifier("detail.savings.\(goal.draft.name)")
                            if !hidden {
                                Text(description(of: event)).font(.footnote).foregroundStyle(.secondary)
                                    .privacySensitive()
                            }
                        }
                    }
                    if entry.savingsLinkedFen > 0 {
                        if !hidden && entry.unassignedTransferFen > 0 {
                            LabeledContent("保留普通转账", value: Yuan.format(entry.unassignedTransferFen))
                                .privacySensitive().accessibilityIdentifier("detail.ordinaryTransfer")
                        }
                        Text("编辑或撤销这笔转账前，请先到储蓄目标中解除关联。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !hidden && entry.unassignedTransferFen > 0 {
                        if snapshot.savings.goals.isEmpty {
                            Button("前往储蓄新建目标") { onOpenSavings(nil) }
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
                            }
                            .accessibilityIdentifier("detail.linkSavings")
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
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
