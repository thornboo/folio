import SwiftUI

struct OnboardingHomeView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dynamicTypeSize) private var typeSize

    let snapshot: LedgerSnapshot
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    private let accountKinds: [AccountKind] = AccountKind.cashKinds + [.payLater, .creditCard]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                FolioPageHeader {
                    Button {
                        push(.backup)
                    } label: {
                        Text("从备份恢复")
                            .font(FolioFont.detail.weight(.semibold))
                            .frame(minHeight: FolioLayout.minHit)
                            .contentShape(Rectangle())
                            .foregroundStyle(FolioTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.backup")
                    #if DEBUG
                        .accessibilityValue(ledger.isolatedFixture?.uuidString ?? "")
                    #endif
                }

                if ledger.inbox.count > 0 {
                    Label("收件箱已有 \(ledger.inbox.count) 份账单，添加账户后即可核对。", systemImage: "tray.full")
                        .font(.subheadline)
                        .foregroundStyle(FolioTheme.accent)
                }

                BalanceCard(snapshot: snapshot, hidden: false, showPlan: { push(.plan) }) {
                    present(.account(.bank))
                }

                Button {
                    push(.openingGuide)
                } label: {
                    FolioCard(padding: 16, cornerRadius: 20) {
                        HStack(spacing: 12) {
                            FolioIconBadge(symbol: "list.number", color: FolioTheme.accent, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("开账向导").font(FolioFont.headline).foregroundStyle(.primary)
                                Text("核对余额与欠款，迁移 iCost 或鲨鱼记账")
                                    .font(FolioFont.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.openingGuide")

                VStack(alignment: .leading, spacing: 2) {
                    Text("账本保存在本机，无需注册。邮箱和外部 AI 均可不启用。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        push(.privacy)
                    } label: {
                        Label("隐私政策与数据使用", systemImage: "hand.raised")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: FolioLayout.minHit)
                    }
                    .accessibilityIdentifier("home.privacy")
                }

                VStack(alignment: .leading, spacing: 12) {
                    FolioSectionHeader("选择常用账户开始", subtitle: "只需名称和余额，无需卡号或登录")
                    let columns = [GridItem(.adaptive(minimum: typeSize >= .xxLarge ? 264 : 154), spacing: 12)]
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(accountKinds, id: \.self) { kind in
                            let style = FolioCategoryStyle.forAccount(kind)
                            Button {
                                present(.account(kind))
                            } label: {
                                FolioCard(padding: 15, cornerRadius: 20) {
                                    HStack(spacing: 12) {
                                        FolioIconBadge(symbol: style.symbol, color: style.color, size: 40)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(kind.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(kind.isCredit ? "信用账户" : "现金类")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("start.\(kind.rawValue)")
                        }
                    }
                }

                Button {
                    push(.wishlist)
                } label: {
                    FolioCard(padding: 16, cornerRadius: 20) {
                        HStack(spacing: 12) {
                            FolioIconBadge(
                                symbol: "heart.fill", color: Color(red: 0.92, green: 0.30, blue: 0.50), size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("心愿单").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text("先记下想买的东西，再慢慢攒钱")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.wishes")

                #if DEBUG
                    AgentReviewEntry(demo: true) { push(.agentDemo) }
                #endif
                Button {
                    push(.models)
                } label: {
                    Label("AI 与隐私", systemImage: "lock.shield")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("home.models")
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct HomeTabView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.horizontalSizeClass) private var widthClass
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void
    let switchTab: (FolioTab, PlanSegment?) -> Void

    private var todayDay: String { snapshot.plan.window.today }

    private var nextUpcoming: Upcoming? {
        Upcoming.timeline(snapshot.plan).first { snapshot.plan.window.includes($0.day) }
    }

    var body: some View {
        let entries = snapshot.entries.filter { $0.businessDay == todayDay && !$0.isReversed }
        let status = !hidden && ledger.acceptsShares ? ledger.reconciliationStatus(for: snapshot) : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                FolioPageHeader {
                    Button {
                        push(.questions)
                    } label: {
                        Label("问 folio", systemImage: "text.bubble.fill")
                            .font(FolioFont.detail.weight(.semibold))
                            .foregroundStyle(FolioTheme.onAccentSoft)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(FolioTheme.accentSoft, in: Capsule())
                            .frame(minHeight: FolioLayout.minHit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.questions")
                }

                BalanceCard(
                    snapshot: snapshot,
                    hidden: hidden,
                    estimated: status?.estimated == true,
                    toggleMask: { hidden.toggle() },
                    showPlan: { switchTab(.plan, .budget) },
                    action: {
                        if snapshot.accounts.isEmpty {
                            present(.account(.bank))
                        } else if snapshot.plan.projection == nil {
                            switchTab(.plan, .budget)
                        } else {
                            present(.trial)
                        }
                    },
                    quickRecord: { present(.record(nil)) }
                )

                if let due = status?.due {
                    HomeRowGroup {
                        Button { push(.imports) } label: {
                            HomeSummaryRow(
                                symbol: "calendar.badge.clock", tint: FolioTheme.warning,
                                title: "\(due.names)待核对", detail: due.period.label)
                        }
                        .privacySensitive()
                        .accessibilityIdentifier("home.reconciliation")
                    }
                }

                if !hidden, ledger.acceptsShares {
                    BookkeepingOverview(
                        snapshot: snapshot, home: true, expenseCount: entries.count { $0.expenseFen > 0 }
                    ) { destination in
                        switch destination {
                        case .inbox: push(.imports)
                        case .history: push(.importHistory)
                        }
                    }
                } else {
                    HomeRowGroup {
                        HomeSummaryRow(
                            symbol: "calendar", title: "今日支出",
                            detail: hidden ? "金额已隐藏" : "", value: hidden ? "••••" : Yuan.format(snapshot.todayExpenseFen),
                            valueID: "home.spent", disclosure: false)
                    }
                    .privacySensitive()
                }

                FinancialAnalysisEntry(
                    hidden: hidden, payer: snapshot.plan.gaps.first,
                    paymentPlan: { switchTab(.plan, .budget) },
                    open: { push(.analysis($0)) },
                    openMerchant: { push(.smallSpending($0)) }
                )

                todayCard(entries: entries)
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
    }

    private func todayCard(entries: [LedgerEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeSectionLink(title: "今日动态", context: "全部账单") {
                switchTab(.activity, nil)
            }
            .accessibilityIdentifier("home.history")

            HomeRowGroup {
                let next = nextUpcoming
                if let next {
                    upcomingRow(next)
                    if !entries.isEmpty { FolioDivider() }
                }

                if entries.isEmpty, next == nil {
                    Button { present(.record(nil)) } label: {
                        HomeSummaryRow(symbol: "plus", title: "今天还没记账", detail: "手动补记一笔")
                    }
                }
                ForEach(Array(entries.prefix(4).enumerated()), id: \.element.id) { index, entry in
                    let sources = snapshot.imports.linked[entry.id] ?? []
                    if index > 0 { FolioDivider() }
                    EntryRow(
                        entry: entry, hidden: hidden,
                        onEdit: entry.canFullEdit(sources: sources) || entry.canEditCategory
                            ? { present(.editEntry(entry, entry.canFullEdit(sources: sources))) }
                            : nil
                    ) {
                        present(.detail(entry))
                    }
                }
                if entries.count > 4 {
                    Button { push(.history(.day(todayDay))) } label: {
                        Text("查看今天的全部 \(entries.count) 笔账单")
                            .font(FolioFont.detail.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                    }
                }
            }
        }
    }

    private func upcomingRow(_ item: Upcoming) -> some View {
        Button {
            switch item {
            case .bill(let bill):
                present(.bill(bill))
            case .debt(let debt):
                if let planID = debt.planID {
                    push(.financingPlan(planID))
                    return
                }
                guard snapshot.creditAccounts.contains(where: { $0.id == debt.creditID }) else {
                    switchTab(.plan, .budget)
                    return
                }
                if let id = debt.statementID {
                    push(.statement(debt.creditID, id))
                } else {
                    push(.credit(debt.creditID))
                }
            }
        } label: {
            let overdue = item.day < snapshot.plan.window.today
            let title =
                switch item {
                case .debt(let debt) where hidden && debt.planID != nil: "分期或借款"
                default: item.name
                }
            HomeSummaryRow(
                symbol: item.symbol, tint: overdue ? FolioTheme.danger : FolioTheme.accent,
                title: title, detail: item.timing(on: snapshot.plan.window.today),
                value: hidden ? "••••" : Yuan.format(item.amount),
                valueColor: overdue && !hidden ? FolioTheme.danger : FolioTheme.text)
        }
        .accessibilityIdentifier("home.next")
        .privacySensitive()
    }
}

/// A single heading remains tappable independently of the rows it describes.
struct HomeSectionLink: View {
    let title: String
    let context: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(FolioFont.section)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(FolioTheme.secondaryText)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Text(context)
                    .font(FolioFont.detail)
                    .foregroundStyle(FolioTheme.secondaryText)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FolioTheme.text)
        .multilineTextAlignment(.leading)
        .accessibilityAddTraits(.isHeader)
    }
}

struct HomeRowGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        FolioCard(padding: 0) {
            VStack(spacing: 0) { content }
                .padding(.horizontal, FolioLayout.cardInset)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.leading)
    }
}

struct HomeSummaryRow: View {
    let symbol: String
    var tint: Color = FolioTheme.accent
    let title: String
    let detail: String
    var value: String? = nil
    var valueColor: Color = FolioTheme.text
    var valueID: String? = nil
    var disclosure = true

    var body: some View {
        FolioLedgerLine(symbol: symbol, tint: tint, disclosure: disclosure) {
            Text(title).font(FolioFont.headline)
            if !detail.isEmpty {
                Text(detail).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
        } value: {
            if let value {
                let text = Text(value).font(FolioFont.amount).foregroundStyle(valueColor)
                if let valueID {
                    text.accessibilityIdentifier(valueID)
                } else {
                    text
                }
            }
        }
    }
}
