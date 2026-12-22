import SwiftUI

/// Home and the import center share this summary. Pending work has its own
/// button so a user can go straight to unresolved decisions.
struct BookkeepingOverview: View {
    enum Destination { case inbox, history }

    @Environment(LedgerSession.self) private var ledger
    @State private var showing = false
    @State private var next: Destination?
    let snapshot: LedgerSnapshot
    let home: Bool
    var expenseCount = 0
    let open: (Destination) -> Void

    var body: some View {
        let report = snapshot.imports.report()
        Group {
            if home {
                dailyOverview(report)
            } else {
                Button { showing = true } label: {
                    row(title: "记账日报", detail: summary(report), icon: "calendar", color: FolioTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("posting.todayReport")
            }
        }
        .privacySensitive()
        .sheet(isPresented: $showing, onDismiss: followSelection) {
            AmountVisibilityGate {
                NavigationStack {
                    BookkeepingDayView { destination in
                        next = destination
                        showing = false
                    }
                }
            }
        }
    }

    private func dailyOverview(_ report: BookkeepingReport) -> some View {
        let agenda = ledger.agenda(for: snapshot)
        let detail = report.hasActivity ? summary(report) : (expenseCount == 0 ? "今天暂无消费" : "\(expenseCount) 笔消费")
        return VStack(alignment: .leading, spacing: 0) {
            HomeSectionLink(title: "记账日报", context: "今天") { showing = true }
                .accessibilityIdentifier("home.dailyReport")
            HomeRowGroup {
                HomeSummaryRow(
                    symbol: "calendar", title: "今日支出", detail: detail,
                    value: Yuan.format(snapshot.todayExpenseFen), valueID: "home.spent"
                )
                .onTapGesture { showing = true }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: "查看记账日报") { showing = true }
                if agenda.hasAttention {
                    FolioDivider()
                    Button { open(.inbox) } label: {
                        HomeSummaryRow(
                            symbol: "tray", tint: FolioTheme.warning,
                            title: agenda.count > 0 ? "待核对" : "检查账单来源",
                            detail: agenda.summary, value: agenda.count > 0 ? "\(agenda.count) 项" : nil,
                            valueColor: FolioTheme.warning)
                    }
                    .accessibilityLabel(agenda.count > 0 ? "\(agenda.count) 项待处理，\(agenda.summary)" : "检查账单来源，\(agenda.summary)")
                    .accessibilityIdentifier("home.pending")
                }
            }
        }
    }

    private func row(title: String, detail: String, icon: String, color: Color) -> some View {
        FolioCard(padding: 14) {
            HStack(spacing: 12) {
                FolioIconBadge(symbol: icon, color: color, size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private func followSelection() {
        defer { next = nil }
        if let next { open(next) }
    }

    private func summary(_ report: BookkeepingReport) -> String {
        if report.automaticCount > 0, let amount = report.automaticFen {
            return "今日自动入账 \(report.automaticCount) 笔 · \(Yuan.format(amount))"
        }
        if report.processedCount > 0 {
            let total = "今日整理 \(report.processedCount) 笔"
            if report.settledCount > 0 { return total + " · 已核销 \(report.settledCount) 笔" }
            if report.duplicates > 0 { return total + " · 跳过重复 \(report.duplicates) 条" }
            return total
        }
        if report.hasActivity {
            return "今日跳过 \(report.duplicates + report.skipped) 条，其中重复 \(report.duplicates) 条"
        }
        return "查看今日净支出和账单整理进度"
    }
}

private struct BookkeepingDayView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var showAll = false
    let open: (BookkeepingOverview.Destination) -> Void

    var body: some View {
        Group {
            if phase == .active, case .ready(let snapshot) = ledger.state, ledger.acceptsShares {
                let report = snapshot.imports.report()
                let agenda = ledger.agenda(for: snapshot)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        LedgerBanner {
                            HStack {
                                Text("今日净支出").font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(snapshot.plan.window.today).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(Yuan.format(snapshot.todayExpenseFen))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                                .accessibilityIdentifier("daily.net")
                            Text("按消费发生日统计，已扣除相关退款。")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            FolioSectionHeader("今日整理", subtitle: "\(report.processedCount) 笔交易")
                            FolioCard(padding: 16) {
                                VStack(alignment: .leading, spacing: 13) {
                                    metric(
                                        "自动入账", "\(report.automaticCount) 笔", "automatic",
                                        amount: report.automaticFen.map { Yuan.format($0) } ?? "金额暂不可用")
                                    FolioDivider(inset: 0)
                                    metric("手动确认入账", "\(report.manualCount) 笔", "manual")
                                    metric("关联已有交易", "\(report.linkedCount) 笔", "linked")
                                    if report.settledCount > 0 {
                                        metric("其中已核销通知", "\(report.settledCount) 笔", "settled")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                    if report.duplicates > 0 || report.skipped > 0 {
                                        FolioDivider(inset: 0)
                                        metric("重复凭证", "\(report.duplicates) 条", "duplicates")
                                        metric("其他跳过", "\(report.skipped) 条", "skipped")
                                    }
                                }.font(.subheadline)
                            }
                            Text("按北京时间统计今天处理的账单和通知。同一笔可以先入账再核销，整理总数只计一次。")
                                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                        inbox(agenda)
                        if !report.automatic.isEmpty { expenses(report.automatic) }
                        if !snapshot.imports.batches.isEmpty {
                            Button {
                                open(.history)
                            } label: {
                                Label("查看导入记录和撤销", systemImage: "clock.arrow.circlepath")
                                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .accessibilityIdentifier("daily.history")
                        }
                    }
                    .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
                }
            } else {
                Color.clear
            }
        }
        .privacySensitive()
        .folioCanvasBackground()
        .navigationTitle("记账日报")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }.accessibilityIdentifier("daily.done")
            }
        }
    }

    private func metric(_ title: String, _ value: String, _ id: String, amount: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            if amount != nil { Text(value).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Text(amount ?? value).fontWeight(.semibold).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("daily.\(id)")
    }

    private func inbox(_ agenda: InboxAgenda) -> some View {
        Button {
            open(.inbox)
        } label: {
            FolioCard(padding: 16) {
                HStack(spacing: 12) {
                    FolioIconBadge(
                        symbol: agenda.hasAttention ? "tray.full.fill" : "tray",
                        color: agenda.hasAttention ? .orange : FolioTheme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(agenda.count > 0 ? "还有 \(agenda.count) 项待处理" : "账单收件箱")
                            .font(.headline)
                        Text(agenda.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
            }
        }.buttonStyle(.plain).accessibilityIdentifier("daily.inbox")
    }

    private func expenses(_ expenses: [StandingExpense]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("自动入账明细", subtitle: "按原始入账金额")
            FolioCard(padding: 16) {
                VStack(spacing: 12) {
                    ForEach(expenses.prefix(showAll ? expenses.count : 4)) { item in
                        if item.id != expenses.first?.id { FolioDivider(inset: 0) }
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.merchant).font(.subheadline.weight(.semibold))
                                Text([item.source?.name, item.account].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Yuan.format(item.amountFen)).font(.subheadline.bold()).monospacedDigit()
                        }.accessibilityElement(children: .combine)
                    }
                    if expenses.count > 4 {
                        Button(showAll ? "收起" : "查看全部 \(expenses.count) 笔") { showAll.toggle() }
                            .font(.subheadline.weight(.medium))
                    }
                }
            }
        }
    }
}
