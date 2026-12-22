import SwiftUI

struct ActivityTabView: View {
    private enum TypeFilter: String, CaseIterable, Hashable {
        case all = "全部"
        case expense = "支出"
        case income = "收入"
        case transfer = "转账"
        case financing = "借贷"

        func includes(_ entry: LedgerEntry) -> Bool {
            switch self {
            case .all: true
            case .expense: entry.kind == .expense || entry.kind == .refund || entry.expenseFen > 0
            case .income: (entry.kind == .income && !entry.isExpenseRecovery) || entry.incomeFen > 0
            case .transfer: entry.kind == .transfer || (entry.kind == .repayment && entry.financing == nil)
            case .financing: entry.financing != nil
            }
        }

        var scope: String {
            switch self {
            case .all: "全部类型"
            case .expense: "支出与退款"
            case .income: "收入"
            case .transfer: "转账与非分期信用还款"
            case .financing: "借贷与分期收还款"
            }
        }
    }

    let snapshot: LedgerSnapshot
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var hidden: Bool
    @Binding var smallLimit: Int
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    @State private var search = ""
    @State private var filter: TypeFilter = .all
    @State private var showReversed = false
    @State private var monthOffset = 0
    @State private var showCategories = false
    @FocusState private var searching: Bool

    private var month: Date {
        Calendar(identifier: .gregorian).date(byAdding: .month, value: monthOffset, to: Date()) ?? Date()
    }

    private var monthTitle: String {
        month.formatted(.dateTime.year().month().locale(Locale(identifier: "zh_CN")))
    }

    private var query: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var needsFilter: Bool {
        filter != .all || showReversed || !query.isEmpty
    }

    var body: some View {
        let query = self.query
        let prefix = BusinessDay.local(month).prefix(7)
        let range = query.isEmpty
            ? snapshot.entries.filter { $0.businessDay.hasPrefix(prefix) }
            : snapshot.entries.filter { $0.matchesLedgerSearch(query) }
        let results = range.filter { (showReversed || !$0.isReversed) && filter.includes($0) }
        let groups = Dictionary(grouping: results, by: \.businessDay)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                searchBar
                if query.isEmpty {
                    monthCard(entries: range)
                }
                filters
                if needsFilter {
                    scopeLine(results.count)
                }
                if results.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: FolioLayout.sectionGap) {
                        ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                            LedgerDaySection(title: dayTitle(day), entries: groups[day] ?? [], hidden: hidden) { entry in
                                let sources = snapshot.imports.linked[entry.id] ?? []
                                let full = entry.canFullEdit(sources: sources)
                                EntryRow(
                                    entry: entry, hidden: hidden,
                                    onEdit: full || entry.canEditCategory ? { present(.editEntry(entry, full)) } : nil
                                ) {
                                    present(.detail(entry))
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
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
        .onChange(of: hidden) { showCategories = false }
    }

    private var header: some View {
        let count = hidden ? 0 : ledger.agenda(for: snapshot).count
        return FolioPageHeader("账单") {
            HStack(spacing: 10) {
                Button {
                    searching = false
                    push(.imports)
                } label: {
                    Label(count > 0 ? "收件箱 (\(count))" : "收件箱", systemImage: "tray")
                        .font(FolioFont.detail.weight(.semibold))
                        .foregroundStyle(FolioTheme.onAccentSoft)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(FolioTheme.accentSoft, in: Capsule())
                        .frame(minHeight: FolioLayout.minHit)
                        .contentShape(Rectangle())
                }
                .accessibilityHint("导入账单、处理待核对记录")
                .accessibilityIdentifier("history.imports")

                Menu {
                    Button("拆分与回款", systemImage: "person.2") { push(.expenses) }
                    Button("批量修正", systemImage: "checklist") { push(.corrections) }
                    Button("迁移历史账单", systemImage: "square.and.arrow.down") { push(.ledgerMigration) }
                    Button("开账向导", systemImage: "list.number") { push(.openingGuide) }
                    Button("商户管理", systemImage: "storefront") { push(.merchants) }
                    Button("账本健康检查", systemImage: "stethoscope") { push(.health) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                }
                .accessibilityLabel("整理账单")
                .accessibilityIdentifier("history.organize")

                Button(action: record) {
                    Image(systemName: "plus")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(FolioTheme.text)
                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                        .background(FolioTheme.card, in: Circle())
                }
                .accessibilityLabel(snapshot.isEmpty ? "添加账户" : "记一笔")
                .accessibilityIdentifier("activity.record")
            }
            .buttonStyle(.plain)
        }
    }

    private func record() {
        searching = false
        present(snapshot.isEmpty ? .account(.bank) : .record(nil))
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(FolioTheme.secondaryText)
                .accessibilityHidden(true)
            TextField("搜索商户、分类、备注或账户", text: $search)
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
                        .foregroundStyle(FolioTheme.secondaryText)
                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .font(FolioFont.detail)
        .padding(.leading, 16)
        .padding(.trailing, search.isEmpty ? 16 : 0)
        .frame(minHeight: FolioLayout.minHit)
        .background(FolioTheme.card, in: Capsule())
    }

    private func monthCard(entries: [LedgerEntry]) -> some View {
        let totals = LedgerTotals(entries)
        return FolioCard(padding: 0) {
            VStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        monthSelector.fixedSize().padding(.leading, -10)
                        Spacer(minLength: 0)
                        monthActions(totals).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        monthSelector.padding(.leading, -10)
                        monthActions(totals)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        metrics(totals, inline: false)
                    }
                    VStack(spacing: 8) {
                        metrics(totals, inline: true)
                    }
                }
                .privacySensitive()

                if showCategories, !hidden, let total = totals.expenses, total > 0 {
                    breakdown(entries, total: total)
                }
                FolioDivider(inset: 0)
                shortcuts.padding(.top, -8)
            }
            .padding(.horizontal, FolioLayout.cardInset)
            .padding(.vertical, 6)
        }
    }

    private var monthSelector: some View {
        HStack(spacing: 0) {
            monthButton(next: false)
            Text(monthTitle)
                .font(FolioFont.headline)
                .foregroundStyle(FolioTheme.text)
                .multilineTextAlignment(.center)
            monthButton(next: true)
        }
    }

    private func monthButton(next: Bool) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            monthOffset += next ? 1 : -1
            showCategories = false
        } label: {
            Image(systemName: next ? "chevron.right" : "chevron.left")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(next && monthOffset == 0 ? FolioTheme.border : FolioTheme.secondaryText)
                .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next && monthOffset >= 0)
        .accessibilityLabel(next ? "下个月" : "上个月")
        .accessibilityIdentifier(next ? "activity.nextMonth" : "activity.prevMonth")
    }

    private func monthActions(_ totals: LedgerTotals) -> some View {
        HStack(spacing: 12) {
            if monthOffset < 0 {
                Button("回本月") {
                    monthOffset = 0
                    showCategories = false
                }
                .frame(minHeight: FolioLayout.minHit)
            }
            if !hidden, let total = totals.expenses, total > 0 {
                Button {
                    showCategories.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("分类明细")
                        Image(systemName: showCategories ? "chevron.up" : "chevron.down").font(.caption.bold())
                    }
                    .frame(minHeight: FolioLayout.minHit)
                    .contentShape(Rectangle())
                }
                .accessibilityValue(showCategories ? "已展开" : "已收起")
                .accessibilityIdentifier("activity.categories")
            }
        }
        .font(FolioFont.detail.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(FolioTheme.accent)
    }

    @ViewBuilder private func metrics(_ totals: LedgerTotals, inline: Bool) -> some View {
        metric("支出", totals.expenses, FolioTheme.text, inline: inline)
        metric("收入", totals.income, FolioTheme.positive, inline: inline)
        metric("结余", totals.net, (totals.net ?? 0) < 0 ? FolioTheme.warning : FolioTheme.text, inline: inline)
    }

    @ViewBuilder private func metric(_ label: String, _ fen: Int64?, _ tint: Color, inline: Bool) -> some View {
        let title = Text(label).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
        let value = FolioLedgerAmount(hidden ? "••••" : fen.map(Yuan.format) ?? "待核对")
            .font(.system(.headline, design: .rounded, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(hidden ? FolioTheme.secondaryText : tint)
        if inline {
            HStack(alignment: .firstTextBaseline) {
                title.fixedSize()
                Spacer(minLength: 4)
                value.multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                title
                value
            }
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private func breakdown(_ entries: [LedgerEntry], total: Int64) -> some View {
        let amounts = entries.reduce(into: [String: Int64]()) { result, entry in
            result.merge(entry.categoryTotals(primary: false), uniquingKeysWith: +)
        }
        let names = amounts.keys.sorted { a, b in
            let first = amounts[a, default: 0], second = amounts[b, default: 0]
            return first == second ? a < b : first > second
        }
        return VStack(alignment: .leading, spacing: 12) {
            FolioDivider(inset: 0)
            Text("当月个人支出分类 · 已扣除关联退款")
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            ForEach(names, id: \.self) { name in
                let amount = amounts[name, default: 0]
                let ratio = Double(amount) / Double(total)
                VStack(spacing: 6) {
                    LabeledContent {
                        FolioLedgerAmount(Yuan.format(amount)).foregroundStyle(FolioTheme.text)
                    } label: {
                        Text(name)
                    }
                    .font(FolioFont.detail)
                    FolioProgressBar(fraction: ratio, height: 5)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(name)，\(Yuan.format(amount))，占当月支出 \(ratio.formatted(.percent))")
            }
        }
        .privacySensitive()
    }

    private var shortcuts: some View {
        let small = hidden ? nil : try? SmallSpending(
            entries: snapshot.entries, today: snapshot.plan.window.today, limitFen: Int64(smallLimit))
        let agent = AgentReviewEntry(
            demo: false, pending: hidden ? 0 : snapshot.imports.pending.count,
            ruleCount: hidden ? 0 : ledger.habits.suggestions.count
        ) { push(.agent) }

        return Group {
            if let small, !small.entries.isEmpty {
                let smallLink = Button { push(.smallSpending(nil)) } label: {
                    HStack(spacing: 5) {
                        Text("近 30 天小额消费")
                        Text(Yuan.format(small.totalFen))
                            .font(FolioFont.detail.weight(.semibold))
                            .monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .frame(minHeight: FolioLayout.minHit)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("近 30 天小额消费，\(Yuan.format(small.totalFen))")
                .accessibilityIdentifier("home.small")
                .privacySensitive()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        agent.fixedSize()
                        Spacer(minLength: 0)
                        smallLink.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        agent
                        smallLink
                    }
                }
            } else {
                agent
            }
        }
        .buttonStyle(.plain)
        .font(FolioFont.detail.weight(.medium))
        .foregroundStyle(FolioTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filters: some View {
        HStack(spacing: 10) {
            let options = Picker("交易类型", selection: $filter) {
                ForEach(TypeFilter.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            if typeSize.isAccessibilitySize {
                options.pickerStyle(.menu).frame(maxWidth: .infinity, minHeight: FolioLayout.minHit, alignment: .leading)
            } else {
                options.pickerStyle(.segmented)
            }
            if snapshot.entries.contains(where: \.isReversed) {
                Button { showReversed.toggle() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(showReversed ? FolioTheme.onAccentSoft : FolioTheme.secondaryText)
                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                        .background(showReversed ? FolioTheme.accentSoft : FolioTheme.card, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("包含已撤销账单")
                .accessibilityAddTraits(showReversed ? .isSelected : [])
                .accessibilityIdentifier("activity.reversedChip")
            }
        }
        .frame(minHeight: FolioLayout.minHit)
    }

    private func scopeLine(_ count: Int) -> some View {
        let location = query.isEmpty ? "当月" : "跨月搜索"
        let scope = "\(location) · \(filter.scope)" + (showReversed ? " · 含已撤销" : "")
        return HStack(spacing: 8) {
            Text(scope)
                .accessibilityIdentifier("activity.scope")
            Spacer(minLength: 0)
            Text("\(count) 笔").monospacedDigit()
        }
        .font(FolioFont.detail)
        .foregroundStyle(FolioTheme.secondaryText)
        .padding(.horizontal, 4)
    }

    private var emptyState: some View {
        FolioCard(padding: 24) {
            VStack(spacing: 12) {
                FolioIconBadge(symbol: needsFilter ? "magnifyingglass" : "tray", color: FolioTheme.accent, size: 48)
                Text(needsFilter ? "没有符合条件的账单" : "\(monthTitle)还没有账单")
                    .font(FolioFont.headline)
                if needsFilter {
                    Button("清除筛选") {
                        search = ""
                        searching = false
                        filter = .all
                        showReversed = false
                    }
                    .accessibilityIdentifier("activity.clearFilters")
                } else if monthOffset < 0 {
                    Button("查看本月账单") { monthOffset = 0 }
                } else {
                    Button(snapshot.isEmpty ? "添加第一个账户" : "记一笔", action: record)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .buttonStyle(FolioPrimaryActionStyle())
        }
    }

    private func dayTitle(_ day: String) -> String {
        let today = Date()
        if day == BusinessDay.local(today) { return "今天" }
        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today),
            day == BusinessDay.local(yesterday) { return "昨天" }
        let parts = day.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let date = Int(parts[2]) else { return day }
        return (query.isEmpty ? "" : "\(parts[0])年") + "\(month)月\(date)日"
    }
}
