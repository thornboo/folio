import SwiftUI

struct SavingsHistoryRow: View {
    let event: SavingsEvent
    let accounts: [LedgerAccount]
    let hidden: Bool
    let canUndo: Bool
    let entry: LedgerEntry?
    let onOpenEntry: (LedgerEntry) -> Void
    let onUndo: () -> Void
    @State private var confirming = false

    private var title: String {
        switch event.kind {
        case .reserve: "原卡预留"
        case .transfer: event.movedFen == 0 ? "转账存入" : "关联转账"
        case .withdraw: event.transferID == nil ? "取出" : "转回取出"
        }
    }

    private var source: String { accounts.first { $0.id == event.accountID }?.name ?? "原账户" }

    private var path: String {
        guard let destination = accounts.first(where: { $0.id == event.destinationID }) else { return source }
        return "\(source) → \(destination.name)"
    }

    private var effect: String {
        guard !hidden else { return "••••" }
        if event.changeFen == 0 { return "仅转存" }
        return (event.changeFen > 0 ? "+" : "") + Yuan.format(event.changeFen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold))
                if event.isUndone { Text("已撤销").font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 2)
                Text(effect).font(.subheadline.bold()).monospacedDigit().privacySensitive()
                    .strikethrough(event.isUndone && !hidden)
            }
            Text("\(event.day) · \(path)").font(.caption).foregroundStyle(.secondary)
            if !hidden && event.movedFen > 0 {
                Text("关联 \(Yuan.format(event.amountFen))，其中已预留 \(Yuan.format(event.movedFen))")
                    .font(.caption).foregroundStyle(.secondary).privacySensitive()
            }
            if entry != nil || (!hidden && canUndo) {
                HStack {
                    if let entry {
                        Button("查看转账") { onOpenEntry(entry) }
                            .accessibilityIdentifier("savings.receipt")
                    }
                    Spacer()
                    if !hidden && canUndo {
                        Button(event.transferID == nil ? "撤销" : "解除关联") { confirming = true }
                            .accessibilityIdentifier("savings.undo")
                            .confirmationDialog(
                                event.transferID == nil ? "撤销这笔\(title)？" : "解除这笔转账的储蓄关联？",
                                isPresented: $confirming, titleVisibility: .visible
                            ) {
                                Button("确认撤销", role: .destructive, action: onUndo)
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text(undoMessage)
                            }
                    }
                }
                .font(.footnote.weight(.medium))
                .frame(minHeight: 32)
            }
            if !hidden && !event.isUndone && !canUndo && event.transferID != nil {
                Text("如需解除关联，请先核对并撤销后续存取。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(event.isUndone ? Color.secondary : .primary)
        .tint(FolioTheme.accent)
    }

    private var undoMessage: String {
        guard !hidden else { return "请先显示金额，核对本次变化。" }
        var message = event.transferID == nil ? "账户余额不变。" : "保留原转账，账户余额不变。"
        if event.movedFen > 0 {
            message += "原预留 \(Yuan.format(event.movedFen)) 将恢复到「\(source)」。"
        }
        if event.changeFen > 0 {
            message += "可支配金额增加 \(Yuan.format(event.changeFen))。"
        } else if event.changeFen < 0 {
            message += "恢复取出前的预留，可支配金额减少 \(Yuan.format(event.amountFen))。"
        } else {
            message += "可支配金额不变。"
        }
        return message
    }
}
