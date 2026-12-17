import SwiftUI

struct AgentSuggestions: View {
    let book: AgentActionBook
    let propose: ([AgentChange]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("支出分类", subtitle: "逐项选择，最多 20 笔")
            NavigationLink(value: AgentActionRoute.classify) {
                FolioCard(padding: 16) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "tag.fill", color: FolioTheme.accent, size: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("批量分类").font(.headline)
                            Text(categoryHint).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("actions.categories")
        }
        if !book.review.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                FolioSectionHeader("逐笔核对", subtitle: "点开查看依据")
                FolioCard(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(book.review.enumerated()), id: \.offset) { index, change in
                            if let item = try? book.difference(for: change), let source = item.event {
                                if index > 0 { FolioDivider(inset: 64) }
                                Button {
                                    propose([change])
                                } label: {
                                    row(item, source)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("actions.\(item.kind.rawValue)")
                            }
                        }
                    }
                }
            }
        }
        let other = book.snapshot.imports.pending.count - book.review.count
        if other > 0 {
            Label("另有 \(other) 笔缺少关联依据，保留在核对清单中。", systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var categoryHint: String {
        guard !book.snapshot.expenseCategories.isEmpty else { return "还没有可用的支出分类" }
        guard !book.expenses.isEmpty else { return "暂无可调整的支出" }
        let count = book.expenses.count { book.suggestion(for: $0) != nil }
        return count > 0 ? "\(count) 笔建议 · 可自行调整" : "\(book.expenses.count) 笔支出可选"
    }

    private func row(_ change: AgentDifference, _ event: ImportEvidence) -> some View {
        let refund = change.kind == .refund
        return HStack(alignment: .top, spacing: 12) {
            FolioIconBadge(
                symbol: refund ? "arrow.uturn.left.circle.fill" : "link",
                color: refund ? FolioTheme.positive : FolioTheme.accent, size: 36)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(event.line.merchant).font(.headline).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(Yuan.format(change.amountFen)).font(.headline).monospacedDigit()
                        .minimumScaleFactor(0.72).layoutPriority(1)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                Text(
                    refund
                        ? "核实退款 · \(event.source.name)退回\(change.entry.accountName)"
                        : "关联重复流水 · 只计算一次消费"
                )
                .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .contentShape(Rectangle())
    }
}

struct AgentCategorySelection: View {
    let book: AgentActionBook
    var entryIDs: Set<String>?
    let present: ([AgentChange]) -> Void
    private struct Choice {
        let id: String
        let picked: Bool
    }
    @State private var selected: [String: Choice] = [:]
    @State private var filter = ""

    private var ordered: [LedgerEntry] {
        let eligible = book.expenses.filter { entryIDs?.contains($0.id) ?? true }
        let suggested = eligible.filter { book.suggestion(for: $0) != nil }
        let available = eligible.filter { book.suggestion(for: $0) == nil }
        return suggested + available
    }

    private var visible: [LedgerEntry] {
        if filter.isEmpty { return ordered }
        return ordered.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.accountName.localizedCaseInsensitiveContains(filter)
        }
    }

    private var locked: Int {
        book.snapshot.entries.count {
            (entryIDs?.contains($0.id) ?? true) && $0.kind == .expense && !$0.isReversed
                && $0.classification?.locked == true
        }
    }

    var body: some View {
        let choices = book.snapshot.expenseCategories
        Group {
            if choices.isEmpty {
                ContentUnavailableView(
                    "还没有支出分类", systemImage: "tag",
                    description: Text("先在账单详情中为一笔支出设置分类。这里仅使用已有分类。"))
            } else if !book.expenses.contains(where: { entryIDs?.contains($0.id) ?? true }) {
                ContentUnavailableView(
                    "没有可调整的支出", systemImage: "checkmark.circle",
                    description: Text("已手动确认的分类会保留。需要调整时，可以打开账单详情。"))
            } else {
                selection
            }
        }
        .folioCanvasBackground()
        .navigationTitle("批量分类")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var selection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("已选 \(selected.count) / 20").font(.subheadline.weight(.medium))
                    Spacer()
                    Button(selected.isEmpty ? "选中建议" : "清空") {
                        if !selected.isEmpty {
                            selected.removeAll()
                        } else {
                            for entry in visible where selected.count < 20 {
                                if let category = book.suggestion(for: entry) {
                                    selected[entry.id] = Choice(id: category.id, picked: false)
                                }
                            }
                        }
                    }
                    .disabled(selected.isEmpty && !visible.contains { book.suggestion(for: $0) != nil })
                    .accessibilityIdentifier("actions.selectSuggested")
                }
                .font(.subheadline)
                FolioCard(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { entry in
                            categoryRow(entry)
                            FolioDivider(inset: 56)
                        }
                    }
                }
                if visible.isEmpty { Text("没有匹配的支出").foregroundStyle(.secondary) }
                Text(locked > 0 ? "保留 \(locked) 笔手动锁定的分类。未勾选的支出不变。" : "未勾选的支出不变。确认后分类会锁定。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
        }
        .searchable(text: $filter, prompt: "查找商户或账户")
        .safeAreaInset(edge: .bottom) {
            AgentActionButton(title: "预览 \(selected.count) 笔改动", id: "actions.previewCategories") {
                let changes = ordered.compactMap { entry in
                    selected[entry.id].map {
                        AgentChange.classify(transaction: entry.id, category: $0.id, picked: $0.picked)
                    }
                }
                present(changes)
            }
            .disabled(selected.isEmpty)
        }
    }

    private func categoryRow(_ entry: LedgerEntry) -> some View {
        let choices = book.snapshot.expenseCategories.filter { $0.id != entry.classification?.categoryID }
        let choice = selected[entry.id]?.id
        let suggestion = book.suggestion(for: entry)
        let label = choices.first { $0.id == choice }?.path ?? suggestion?.path
        let full = selected.count == 20 && choice == nil
        return HStack(spacing: 8) {
            Button {
                if choice != nil {
                    selected[entry.id] = nil
                } else if let suggestion {
                    selected[entry.id] = Choice(id: suggestion.id, picked: false)
                }
            } label: {
                Image(systemName: choice == nil ? "circle" : "checkmark.circle.fill")
                    .font(.title2).frame(minWidth: 36, minHeight: 44)
                    .foregroundStyle(choice == nil ? Color.secondary : FolioTheme.accent)
            }
            .accessibilityLabel((choice == nil ? "选择" : "取消选择") + entry.title)
            .disabled(full || (choice == nil && suggestion == nil))
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.title).font(.headline)
                    Spacer(minLength: 0)
                    Text(Yuan.format(entry.amountFen)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        .minimumScaleFactor(0.65).layoutPriority(1)
                }
                Text("\(entry.businessDay) · \(entry.accountName)").font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(choices) { category in
                        Button {
                            selected[entry.id] = Choice(id: category.id, picked: true)
                        } label: {
                            if category.id == choice {
                                Label(category.path, systemImage: "checkmark")
                            } else {
                                Text(category.path)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(entry.category ?? "未分类").foregroundStyle(Color.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(Color.secondary)
                        Text(label ?? (choices.isEmpty ? "无其他分类" : "选择分类"))
                            .fontWeight(.medium)
                        if !choices.isEmpty { Image(systemName: "chevron.up.chevron.down").font(.caption2) }
                    }
                    .font(.subheadline).frame(minHeight: 30)
                }
                .disabled(full || choices.isEmpty)
                .accessibilityIdentifier("actions.pickCategory")
            }
        }
        .padding(.vertical, 12).padding(.leading, 10).padding(.trailing, 16)
    }
}
