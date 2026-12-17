import SwiftUI

struct AgentDecisionHistory: View {
    let book: AgentActionBook
    let scope: Set<String>?
    let reverse: ([String]) -> Void

    var body: some View {
        let receipts = book.history.filter { scope?.contains($0.id) ?? true }
        if receipts.isEmpty {
            ContentUnavailableView(
                "还没有操作记录", systemImage: "clock.arrow.circlepath",
                description: Text("确认分类、关联或退款后，可在这里查看和撤销。"))
        } else {
            let grouped = Dictionary(grouping: receipts, by: \.groupID)
            let ids = receipts.filter { grouped[$0.groupID]?.first?.id == $0.id }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(ids) { item in
                    if let group = grouped[item.groupID] {
                        receiptGroup(group, first: item)
                    }
                }
            }
        }
    }

    private func receiptGroup(_ group: [AgentReceipt], first: AgentReceipt) -> some View {
        let active = group.filter { !$0.undone }
        let candidates = active.filter { book.canReverse($0) }
        return FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    if let rule = first.rule {
                        Text("自动分类 · 规则第 \(rule.revision) 版")
                            .font(.headline).accessibilityIdentifier("actions.rule")
                    } else {
                        Text(first.kind.activity(group.count)).font(.headline)
                    }
                    Spacer(minLength: 4)
                    Text(first.created, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(group) { item in
                    AgentReceiptRow(book: book, item: item)
                }
                if !candidates.isEmpty {
                    FolioDivider(inset: 0)
                    if group.count > 1 {
                        NavigationLink("选择要撤销的分类", value: AgentActionRoute.undo(first.groupID))
                            .font(.subheadline.weight(.medium)).accessibilityIdentifier("actions.undo.classify")
                    } else {
                        Button(first.kind.reverseTitle) { reverse([first.id]) }
                            .font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("actions.undo.\(first.kind.rawValue)")
                    }
                }
            }
        }
    }
}

extension AgentActionBook {
    fileprivate func canReverse(_ item: AgentReceipt) -> Bool {
        (try? difference(for: .undo(request: item.id))) != nil
    }
}

private struct AgentReceiptRow: View {
    let book: AgentActionBook
    let item: AgentReceipt

    private var description: String {
        switch item.kind {
        case .classify: "\(item.priorPath ?? "未分类") → \(item.categoryPath ?? "原分类")"
        case .link: "仅关联来源，金额不变"
        case .refund: "退回原付款账户"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.rule?.merchant ?? book.original(for: item)?.title ?? "原消费")
                Spacer(minLength: 0)
                Text(Yuan.format(item.amountFen)).monospacedDigit().minimumScaleFactor(0.65).layoutPriority(1)
            }
            .font(.subheadline.weight(.medium))
            if item.rule != nil, let entry = book.original(for: item) {
                Text("\(entry.channel ?? "账单导入") · \(entry.accountName)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text(description).font(.footnote).foregroundStyle(.secondary)
            if let rule = item.rule {
                Text("计入 \(String(rule.cycleStart.prefix(7))) 的规则额度，撤销不返还。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if item.undone {
                Label(item.kind == .link ? "已解除关联" : "已撤销", systemImage: "arrow.uturn.backward")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("actions.reversed.\(item.kind.rawValue)")
            } else if !book.canReverse(item) {
                Text(item.kind == .classify ? "分类或来源有后续改动，请先核对后续操作。" : "原流水或关联已有变化，请在账单详情核对。")
                    .font(.footnote).foregroundStyle(FolioTheme.warning)
                    .accessibilityIdentifier("actions.blocked")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AgentUndoSelection: View {
    let book: AgentActionBook
    let group: String
    let scope: Set<String>?
    let present: ([String]) -> Void
    @State private var selected = Set<String>()

    var body: some View {
        let receipts = book.history.filter { $0.groupID == group && (scope?.contains($0.id) ?? true) }
        let available = receipts.filter { book.canReverse($0) }.map(\.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("可撤销 \(available.count) 笔").foregroundStyle(.secondary)
                    Spacer()
                    Button(selected.isEmpty ? "全选可撤销项" : "清空") {
                        selected = selected.isEmpty ? Set(available) : []
                    }
                    .accessibilityIdentifier("actions.selectUndo")
                }
                .font(.subheadline)
                ForEach(receipts) { item in
                    Button {
                        if !selected.insert(item.id).inserted { selected.remove(item.id) }
                    } label: {
                        FolioCard(padding: 16) {
                            HStack(spacing: 12) {
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(selected.contains(item.id) ? FolioTheme.accent : .secondary)
                                AgentReceiptRow(book: book, item: item)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!available.contains(item.id))
                    .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                }
                Text("仅还原勾选的分类及原来的锁定状态，保留项目和标签。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            AgentActionButton(title: "预览撤销 \(selected.count) 笔", id: "actions.previewUndo") {
                present(available.filter { selected.contains($0) })
            }
            .disabled(selected.isEmpty)
        }
        .folioCanvasBackground()
        .navigationTitle("撤销分类")
        .navigationBarTitleDisplayMode(.inline)
    }
}
