import SwiftUI

struct ActivityTabView: View {
    private enum TypeFilter: String, CaseIterable, Hashable {
        case all = "全部"
        case expense = "支出"
        case income = "收入"
        case transfer = "转账"
    }

    let snapshot: LedgerSnapshot
    @Environment(LedgerSession.self) private var ledger
    @Binding var hidden: Bool
    @Binding var smallLimit: Int
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    @State private var search = ""
    @State private var filter: TypeFilter = .all
    @State private var showReversed = false
    @State private var monthOffset = 0
    @FocusState private var searching: Bool

    private var selectedMonthDate: Date {
        let cal = Calendar(identifier: .gregorian)
        return cal.date(byAdding: .month, value: monthOffset, to: Date()) ?? Date()
    }

    private var selectedMonthPrefix: String {
        String(BusinessDay.local(selectedMonthDate).prefix(7))
    }

    private var monthEntries: [LedgerEntry] {
        snapshot.entries.filter { !$0.isReversed && $0.businessDay.hasPrefix(selectedMonthPrefix) }
    }

    private var monthExpenseFen: Int64 {
        monthEntries
            .filter { $0.kind == .expense }
            .reduce(0) { $0 + max(0, $1.amountFen - $1.refundedFen) }
    }

    private var monthIncomeFen: Int64 {
        monthEntries
            .filter { $0.kind == .income }
            .reduce(0) { $0 + $1.amountFen }
    }

    private var smallSummary: SmallSpending? {
        try? SmallSpending(
            entries: snapshot.entries,
            today: snapshot.plan.window.today,
            limitFen: Int64(smallLimit)
        )
    }

    private var categoryBreakdown: [(name: String, amount: Int64, color: Color)] {
        let expenses = monthEntries.filter { $0.kind == .expense && ($0.amountFen - $0.refundedFen) > 0 }
        let grouped = Dictionary(grouping: expenses) { $0.category ?? "未分类" }
        return grouped.map { name, items in
            let sum = items.reduce(Int64(0)) { $0 + max(0, $1.amountFen - $1.refundedFen) }
            let style = FolioCategoryStyle.forCategory(items.first?.primaryCategory, kind: .expense)
            return (name: name, amount: sum, color: style.color)
        }
        .sorted { $0.amount > $1.amount }
    }

    private var filteredEntries: [LedgerEntry] {
        snapshot.entries.filter { entry in
            if !showReversed && entry.isReversed { return false }
            if search.isEmpty && !entry.businessDay.hasPrefix(selectedMonthPrefix) {
                return false
            }
            switch filter {
            case .all: break
            case .expense:
                guard entry.kind == .expense || entry.kind == .refund else { return false }
            case .income:
                guard entry.kind == .income else { return false }
            case .transfer:
                guard entry.kind == .transfer || entry.kind == .repayment else { return false }
            }
            guard !search.isEmpty else { return true }
            let fields = [
                entry.title, entry.subtitle, entry.kind.title,
                entry.category ?? "", entry.channel ?? "", entry.accountName,
            ]
            return fields.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        let grouped = Dictionary(grouping: filteredEntries, by: \.businessDay)
        let days = grouped.keys.sorted(by: >)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    searchBar
                    Button {
                        push(.imports)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.and.arrow.down")
                                .symbolRenderingMode(.hierarchical)
                                .font(.subheadline.weight(.semibold))
                            let count =
                                hidden
                                ? 0
                                : snapshot.imports.pending.count + ledger.inbox.count + ledger.mailSync.pending.count
                            Text(count == 0 ? "导入" : "收件箱(\(count))")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(FolioTheme.accent)
                        .padding(.horizontal, 13)
                        .frame(height: 40)
                        .background(FolioTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history.imports")
                }

                if search.isEmpty {
                    AgentReviewEntry(
                        demo: false, pending: hidden ? 0 : snapshot.imports.pending.count,
                        ruleCount: hidden ? 0 : ledger.habits.suggestions.count
                    ) { push(.agent) }
                    monthlySummaryCard
                }

                filterStrip

                if days.isEmpty {
                    emptyStateCard
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(days, id: \.self) { day in
                            let dayItems = grouped[day] ?? []
                            dayCard(day: day, items: dayItems)
                        }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { searching = false }
            }
        }
        .animation(.snappy(duration: 0.22), value: monthOffset)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("搜索商户、备注、分类或账户", text: $search)
                .font(.subheadline)
                .focused($searching)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("activity.search")
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(FolioTheme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(FolioTheme.border, lineWidth: 1))
    }

    private var monthlySummaryCard: some View {
        let net = monthIncomeFen - monthExpenseFen
        return FolioCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        monthOffset -= 1
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(FolioTheme.cardSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("上个月")
                    .accessibilityIdentifier("activity.prevMonth")

                    Text(selectedMonthTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 4)

                    Button {
                        guard monthOffset < 0 else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        monthOffset += 1
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(monthOffset < 0 ? Color.secondary : Color.secondary.opacity(0.3))
                            .frame(width: 26, height: 26)
                            .background(FolioTheme.cardSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(monthOffset >= 0)
                    .accessibilityLabel("下个月")
                    .accessibilityIdentifier("activity.nextMonth")

                    Spacer()

                    if monthOffset < 0 {
                        Button("回本月") {
                            monthOffset = 0
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                        .buttonStyle(.plain)
                    } else if showReversed {
                        Text("含已撤销")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(FolioTheme.accentSoft, in: Capsule())
                    }
                }

                HStack(spacing: 12) {
                    summaryColumn(label: monthOffset == 0 ? "本月支出" : "当月支出", value: monthExpenseFen, tint: .primary)
                    summaryColumn(
                        label: monthOffset == 0 ? "本月收入" : "当月收入", value: monthIncomeFen, tint: FolioTheme.positive)
                    summaryColumn(
                        label: monthOffset == 0 ? "本月结余" : "当月结余",
                        value: net,
                        tint: net >= 0 ? FolioTheme.accent : FolioTheme.warning
                    )
                }

                if !hidden && monthExpenseFen > 0 && !categoryBreakdown.isEmpty {
                    VStack(spacing: 8) {
                        GeometryReader { proxy in
                            HStack(spacing: 2) {
                                ForEach(Array(categoryBreakdown.prefix(5).enumerated()), id: \.offset) { _, slice in
                                    let share = CGFloat(slice.amount) / CGFloat(monthExpenseFen)
                                    Capsule()
                                        .fill(slice.color)
                                        .frame(width: max(6, proxy.size.width * share - 2))
                                }
                            }
                        }
                        .frame(height: 8)

                        HStack(spacing: 12) {
                            ForEach(Array(categoryBreakdown.prefix(3).enumerated()), id: \.offset) { _, slice in
                                HStack(spacing: 5) {
                                    Circle().fill(slice.color).frame(width: 7, height: 7)
                                    Text(slice.name).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    Text(Yuan.format(slice.amount))
                                        .font(.caption2.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.top, 2)
                }

                if let summary = smallSummary, !summary.entries.isEmpty {
                    FolioDivider(inset: 0)
                    Button {
                        push(.smallSpending(nil))
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chart.bar.fill")
                                .symbolRenderingMode(.hierarchical)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FolioTheme.accent)
                            Text("近 30 天小额消费")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            if let top = summary.groups.first, !hidden {
                                Text("· \(top.id.isEmpty ? "高频" : top.id)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(hidden ? "••••" : Yuan.format(summary.totalFen))
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(.primary)
                                .privacySensitive()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.small")
                }
            }
        }
    }

    private func summaryColumn(label: String, value: Int64, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(hidden ? "••••" : Yuan.format(value))
                .font(.system(.headline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .privacySensitive()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TypeFilter.allCases, id: \.self) { option in
                    FolioChip(title: option.rawValue, selected: filter == option) {
                        withAnimation(.snappy(duration: 0.18)) {
                            filter = option
                        }
                    }
                }
                if snapshot.entries.contains(where: \.isReversed) {
                    FolioChip(
                        title: showReversed ? "已含撤销" : "已撤销",
                        symbol: "arrow.uturn.backward",
                        tint: .secondary,
                        selected: showReversed
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            showReversed.toggle()
                        }
                    }
                    .accessibilityIdentifier("activity.reversedChip")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func dayCard(day: String, items: [LedgerEntry]) -> some View {
        let dayExpense =
            items
            .filter { !$0.isReversed && $0.kind == .expense }
            .reduce(Int64(0)) { $0 + max(0, $1.amountFen - $1.refundedFen) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(friendlyDayLabel(day))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if dayExpense > 0 {
                    Text("支 \(hidden ? "••••" : Yuan.format(dayExpense))")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .privacySensitive()
                }
            }
            .padding(.horizontal, 6)

            FolioCard(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                        let sources = snapshot.imports.linked[entry.id] ?? []
                        EntryRow(
                            entry: entry,
                            hidden: hidden,
                            showTime: false,
                            onEdit: entry.canFullEdit(sources: sources) || entry.canEditCategory
                                ? { present(.editEntry(entry, entry.canFullEdit(sources: sources))) }
                                : nil
                        ) {
                            present(.detail(entry))
                        }
                        .padding(.horizontal, 10)
                        if index < items.count - 1 {
                            FolioDivider(inset: 62)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateCard: some View {
        FolioCard(padding: 28) {
            VStack(spacing: 12) {
                FolioIconBadge(
                    symbol: search.isEmpty ? "tray" : "magnifyingglass",
                    color: FolioTheme.accent,
                    size: 52
                )
                Text(search.isEmpty ? "\(selectedMonthTitle)暂无符合条件的账单" : "没有找到「\(search)」")
                    .font(.headline)
                Text(
                    search.isEmpty
                        ? (monthOffset == 0 ? "可以从右上角导入微信/支付宝账单，或在首页记一笔。" : "可以切换其他月份，或在上方输入关键词跨月搜索。")
                        : "换个关键词试试，或清除筛选条件。"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                if search.isEmpty && !showReversed && snapshot.entries.contains(where: \.isReversed) {
                    Button("查看已撤销记录") { showReversed = true }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var selectedMonthTitle: String {
        selectedMonthDate.formatted(.dateTime.year().month().locale(Locale(identifier: "zh_CN")))
    }

    private func friendlyDayLabel(_ day: String) -> String {
        let today = BusinessDay.local(Date())
        if day == today { return "今天 · \(day)" }
        if let yesterday = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: Date()),
            day == BusinessDay.local(yesterday)
        {
            return "昨天 · \(day)"
        }
        return day
    }
}
