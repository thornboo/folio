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
        case .transfer: event.isUndone ? "转账存入" : "已关联转账"
        case .withdraw: event.transferID == nil ? "取出储蓄" : "转回取出"
        }
    }

    private var symbol: String {
        switch event.kind {
        case .reserve: "banknote"
        case .transfer: "arrow.left.arrow.right"
        case .withdraw: "arrow.up.right"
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
        let tint = event.isUndone ? FolioTheme.secondaryText : FolioTheme.transfer
        VStack(alignment: .leading, spacing: 0) {
            FolioLedgerLine(symbol: symbol, tint: tint) {
                Text(title).font(FolioFont.headline)
                    .foregroundStyle(event.isUndone ? FolioTheme.secondaryText : FolioTheme.text)
                Text(path).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                Text(event.day).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(effect).font(FolioFont.amount)
                    .foregroundStyle(hidden ? FolioTheme.secondaryText : tint)
                    .strikethrough(event.isUndone && !hidden)
                    .accessibilityLabel(hidden ? "金额已隐藏" : effect)
                if event.isUndone {
                    Text(event.transferID == nil ? "已撤销" : "已解除关联")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            if !hidden && event.movedFen > 0 && !event.isUndone {
                Text(event.changeFen == 0
                    ? "\(Yuan.format(event.movedFen)) 已在原卡预留，可支配金额不变。"
                    : "关联 \(Yuan.format(event.amountFen))，其中 \(Yuan.format(event.movedFen)) 已预留，只扣差额。")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText).privacySensitive()
            }
            if entry != nil || (!hidden && canUndo) {
                HStack {
                    if let entry {
                        Button { onOpenEntry(entry) } label: {
                            Text("查看转账").frame(minHeight: FolioLayout.minHit)
                        }
                        .accessibilityIdentifier("savings.receipt")
                    }
                    Spacer()
                    if !hidden && canUndo {
                        Button { confirming = true } label: {
                            Text(event.transferID == nil ? "撤销" : "解除关联")
                                .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
                        }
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
                .font(FolioFont.detail.weight(.medium))
            }
            if !hidden && !event.isUndone && !canUndo && event.transferID != nil {
                Text("如需解除关联，请先核对并撤销后续存取。")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    .padding(.bottom, FolioLayout.rowGap)
            }
        }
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
