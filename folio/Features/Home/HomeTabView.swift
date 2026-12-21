import SwiftUI

struct OnboardingHomeView: View {
    @Environment(LedgerSession.self) private var ledger

    let snapshot: LedgerSnapshot
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    private let accountKinds: [AccountKind] = AccountKind.cashKinds + [.payLater, .creditCard]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                FolioPageHeader("folio", roundedTitle: true) {
                    Button {
                        push(.backup)
                    } label: {
                        Text("从备份恢复")
                            .font(.subheadline.weight(.semibold))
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

                VStack(alignment: .leading, spacing: 12) {
                    FolioSectionHeader("选择常用账户开始", subtitle: "只需名称和余额，无需卡号或登录")
                    let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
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
                                                .lineLimit(1)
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

                AgentReviewEntry(demo: true) { push(.agentDemo) }
                Button {
                    push(.models)
                } label: {
                    Label("AI 与隐私", systemImage: "lock.shield")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("home.models")
            }
            .frame(maxWidth: 640)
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
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var smallLimit: Int
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void
    let switchTab: (FolioTab, PlanSegment?) -> Void

    private var todayDay: String { BusinessDay.local(Date()) }

    private var todayActiveEntries: [LedgerEntry] {
        snapshot.entries.filter { $0.businessDay == todayDay && !$0.isReversed }
    }

    private var nextUpcoming: Upcoming? {
        Upcoming.timeline(snapshot.plan).first { snapshot.plan.window.includes($0.day) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text("folio")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .tracking(-0.7)
                        .accessibilityAddTraits(.isHeader)
                    Text(headerSubtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button {
                        push(.questions)
                    } label: {
                        Label("问 folio", systemImage: "text.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(FolioTheme.accentSoft, in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.questions")
                }
                .padding(.horizontal, 4)

                let status = !hidden && ledger.acceptsShares ? ledger.reconciliationStatus(for: snapshot) : nil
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
                    quickRecord: {
                        present(.record(nil))
                    }
                )

                alertsSection(status)
                FinancialAnalysisEntry(
                    hidden: hidden, payer: snapshot.plan.gaps.first, paymentPlan: { switchTab(.plan, .budget) },
                    open: { push(.analysis($0)) })
                todayCard
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
    }

    private var headerSubtitle: String {
        if snapshot.plan.window.usesPayday {
            return "距下次发薪还有 \(snapshot.plan.window.days) 天"
        }
        return Date().formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN")))
    }

    @ViewBuilder
    private func alertsSection(_ status: ReconciliationStatus?) -> some View {
        if let due = status?.due {
            Button {
                push(.imports)
            } label: {
                HStack(spacing: 12) {
                    FolioIconBadge(symbol: "calendar.badge.clock", color: FolioTheme.accent, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(due.names)待核对").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(due.period.label).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                }.padding(14).background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 18))
            }.buttonStyle(.plain).privacySensitive().accessibilityIdentifier("home.reconciliation")
        }
        let incoming = status?.incoming ?? 0
        let report = hidden ? nil : snapshot.imports.postedToday()
        let pending = hidden ? 0 : status?.pending ?? snapshot.imports.pending.count
        if incoming > 0 || pending > 0 || report != nil {
            Button {
                push(.imports)
            } label: {
                HStack(spacing: 12) {
                    FolioIconBadge(symbol: "tray.full.fill", color: FolioTheme.accent, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            incoming > 0
                                ? "收件箱有 \(incoming) 份待处理账单"
                                : pending > 0 ? "有 \(pending) 笔导入流水待确认" : "今日自动入账 \(report?.count ?? 0) 笔"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        Group {
                            if incoming > 0 && pending > 0 {
                                Text("另有 \(pending) 笔流水待确认")
                            } else if let report {
                                Text("今日已自动记入 \(Yuan.format(report.amount)) · 查看记录").privacySensitive()
                            } else {
                                Text("核对后才会更新账户余额")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(
                    FolioTheme.accent.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous)
                        .strokeBorder(FolioTheme.accent.opacity(0.18), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.pending")
        }
    }

    private var todayCard: some View {
        FolioCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("今日动态")
                        .font(.headline.weight(.bold))
                    Spacer()
                    HStack(spacing: 4) {
                        Text("支出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(hidden ? "••••" : Yuan.format(snapshot.todayExpenseFen))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .accessibilityIdentifier("home.spent")
                            .privacySensitive()
                    }
                    Button {
                        switchTab(.activity, nil)
                    } label: {
                        Text("全部")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(FolioTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.history")
                }

                if let next = nextUpcoming {
                    upcomingRow(next)
                    if !todayActiveEntries.isEmpty {
                        FolioDivider(inset: 0)
                    }
                }

                if todayActiveEntries.isEmpty {
                    if nextUpcoming == nil {
                        Button {
                            present(.record(nil))
                        } label: {
                            HStack(spacing: 12) {
                                FolioIconBadge(symbol: "plus", color: FolioTheme.accent, size: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("今天还没记账")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("需要手动补记时，点这里 3 秒记完")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(todayActiveEntries.prefix(4).enumerated()), id: \.element.id) { index, entry in
                            let sources = snapshot.imports.linked[entry.id] ?? []
                            EntryRow(
                                entry: entry,
                                hidden: hidden,
                                onEdit: entry.canFullEdit(sources: sources) || entry.canEditCategory
                                    ? { present(.editEntry(entry, entry.canFullEdit(sources: sources))) }
                                    : nil
                            ) {
                                present(.detail(entry))
                            }
                            if index < min(todayActiveEntries.count, 4) - 1 {
                                FolioDivider()
                            }
                        }
                        if todayActiveEntries.count > 4 {
                            Button {
                                push(.history(.day(todayDay)))
                            } label: {
                                Text("查看今天的全部 \(todayActiveEntries.count) 笔账单")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(FolioTheme.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 12)
                            }
                            .buttonStyle(.plain)
                        }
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
            HStack(spacing: 12) {
                let overdue = item.day < snapshot.plan.window.today
                FolioIconBadge(
                    symbol: item.symbol,
                    color: overdue ? FolioTheme.warning : FolioTheme.accent,
                    size: 38
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(item.timing(on: snapshot.plan.window.today))
                        .font(.caption)
                        .foregroundStyle(overdue ? FolioTheme.warning : .secondary)
                }
                Spacer(minLength: 6)
                Text(hidden ? "••••" : Yuan.format(item.amount))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(.primary)
                    .privacySensitive()
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(
                FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.next")
    }
}
