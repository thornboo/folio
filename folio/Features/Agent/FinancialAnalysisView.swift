import SwiftUI

enum FinancialPage: String, CaseIterable, Hashable {
    case cash = "资金预测"
    case spending = "小额消费"
    case wishes = "心愿影响"
}

struct FinancialAnalysisEntry: View {
    let hidden: Bool
    let payer: FundingGap?
    let paymentPlan: () -> Void
    let open: (FinancialPage) -> Void
    let openMerchant: (String) -> Void
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let visible = !hidden && phase == .active
        let report = visible ? ledger.currentAnalysis : nil
        let spending = report?.spending
        let signal = report?.homeSignal
        let note = signal.flatMap { report?.headline(for: $0) }
        let urgent = signal == .cashGap || signal == .reserveGap || signal == .livingGap
        let gap = visible ? payer : nil
        let hasSpending = spending?.current.entries.isEmpty == false
        let alert = signal == .spendingRise ? nil : note
        let showsPeriod = hasSpending && gap == nil && note == nil

        VStack(alignment: .leading, spacing: 0) {
            HomeSectionLink(title: "财务分析", context: showsPeriod ? "近 30 天" : "查看详情") {
                open(signal?.page ?? .cash)
            }
            .accessibilityIdentifier("home.analysis")
            .accessibilityLabel(note.map { "财务分析，\($0)" } ?? "财务分析，资金预测、小额消费和心愿影响")

            HomeRowGroup {
                if let alert {
                    Button { open(signal?.page ?? .cash) } label: {
                        HomeSummaryRow(
                            symbol: urgent ? "calendar.badge.exclamationmark" : "chart.xyaxis.line",
                            tint: urgent ? FolioTheme.danger : FolioTheme.accent,
                            title: signal?.page.rawValue ?? "资金预测", detail: alert)
                    }
                }
                if let payer = gap {
                    if alert != nil { FolioDivider() }
                    Button(action: paymentPlan) {
                        HomeSummaryRow(
                            symbol: "creditcard.trianglebadge.exclamationmark", tint: FolioTheme.danger,
                            title: payer.name, detail: "扣款账户余额不足",
                            value: "还差 \(Yuan.format(payer.amountFen))", valueColor: FolioTheme.danger)
                    }
                    .accessibilityIdentifier("home.gap")
                }
                if hasSpending, let spending {
                    if alert != nil || gap != nil { FolioDivider() }
                    let count = spending.current.entries.count
                    let summary = showsPeriod ? "共 \(count) 笔" : "近 30 天 \(count) 笔"
                    spendingRows(spending, detail: signal == .spendingRise ? (note ?? summary) : summary)
                } else if alert == nil && gap == nil {
                    Button { open(.cash) } label: {
                        HomeSummaryRow(
                            symbol: "chart.xyaxis.line", title: "资金预测",
                            detail: "查看待付、小额消费和心愿影响")
                    }
                }
                if let item = report?.budgetReview?.alerts.first, let warning = item.warningText {
                    FolioDivider()
                    NavigationLink(value: LedgerDestination.budgets) {
                        HomeSummaryRow(
                            symbol: "gauge.with.dots.needle.67percent", tint: FolioTheme.warning,
                            title: item.title, detail: warning)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("home.budgetAlert")
                }
                if let count = report?.renewalsDue, count > 0 {
                    FolioDivider()
                    NavigationLink(value: LedgerDestination.subscriptions) {
                        HomeSummaryRow(
                            symbol: "repeat.circle", tint: FolioTheme.warning,
                            title: "订阅与续费", detail: "\(count) 项已到提醒日，核对扣款或续订安排")
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("home.renewals")
                }
            }
        }
        .privacySensitive()
    }

    @ViewBuilder private func spendingRows(_ spending: SmallSpendingAnalysis, detail: String) -> some View {
        let current = spending.current
        Button { open(.spending) } label: {
            HomeSummaryRow(
                symbol: "chart.bar", title: "小额消费", detail: detail,
                value: Yuan.format(current.totalFen))
        }
        .accessibilityIdentifier("home.smallSpending")
        if let group = spending.leadingGroup, current.totalFen > 0 {
            FolioDivider()
            let ratio = Double(group.totalFen) / Double(current.totalFen)
            Button { openMerchant(group.id) } label: {
                HomeSummaryRow(
                    symbol: group.entries.first?.categoryStyle.symbol ?? "storefront", tint: FolioTheme.text,
                    title: group.id, detail: "占小额消费的 \(ratio.formatted(.percent.precision(.fractionLength(0))))",
                    value: Yuan.format(group.totalFen))
            }
            .accessibilityIdentifier("home.leadingMerchant")
        }
    }
}

struct FinancialAnalysisView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    // Reopening the same topic should show the ranked evidence, even if the user
    // was looking at another wish or had already scrolled past the warning.
    private struct Selection: Hashable {
        let id = UUID()
        var page: FinancialPage
    }
    @State private var selection: Selection

    init(snapshot: LedgerSnapshot, hidden: Binding<Bool>, page: FinancialPage) {
        self.snapshot = snapshot
        _hidden = hidden
        _selection = State(initialValue: Selection(page: page))
    }

    var body: some View {
        VStack(spacing: 0) {
            if phase != .active || hidden {
                Color.clear
            } else if let report = ledger.currentAnalysis, report.key.revision == snapshot.revision {
                Picker("分析内容", selection: $selection.page) {
                    ForEach(FinancialPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("finance.page")
                .frame(maxWidth: 640).padding(.horizontal, 16).padding(.vertical, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch selection.page {
                        case .cash:
                            FolioCard {
                                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                                    CashOutlookLink(snapshot: snapshot, hidden: hidden)
                                    evidence(report.outlookSignals, in: report)
                                    if !report.budgetSignals.isEmpty {
                                        FolioDivider(inset: 0)
                                        BudgetLink(snapshot: snapshot, hidden: hidden)
                                        evidence(report.budgetSignals, in: report)
                                    }
                                }
                            }
                            CashForecastView(report: report, snapshot: snapshot)
                        case .spending:
                            if let comparison = report.spending {
                                SpendingComparisonView(comparison: comparison, today: report.key.day)
                            } else {
                                ContentUnavailableView(
                                    "无法比较小额消费", systemImage: "chart.bar",
                                    description: Text("请核对单笔上限和账单日期。"))
                                AnalysisLink("查看小额消费", to: .smallSpending(nil), id: "finance.small.all")
                            }
                        case .wishes:
                            WishImpactPanel(snapshot: snapshot, initial: report.purchase?.wish)
                        }
                        AnalysisLink("问 folio", to: .questions, id: "finance.questions")
                    }
                    .frame(maxWidth: 640).padding(.horizontal, 16)
                    .padding(.top, 4).padding(.bottom, 32).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(selection)
            } else if ledger.finances.unavailable {
                ContentUnavailableView(
                    "暂时无法分析", systemImage: "exclamationmark.circle",
                    description: Text("本机整理未完成，账本没有改动。"))
                Button("重新分析") {
                    Task {
                        if let key = ledger.analysisKey { await ledger.finances.refresh(key, in: ledger) }
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                ProgressView("正在本机分析").frame(maxHeight: .infinity)
            }
        }
        .folioCanvasBackground()
        .navigationTitle("财务分析")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if phase == .active, !hidden, let report = ledger.currentAnalysis, report.rankingSignals.count >= 2 {
                NavigationLink {
                    ModelRequestView(mode: .analysis) { signal in
                        selection = Selection(page: signal.page)
                    }
                } label: {
                    Text("AI 排序").font(.subheadline.weight(.medium))
                }
                .accessibilityIdentifier("finance.rank")
            }
            CreditVisibilityButton(hidden: $hidden)
        }
        .privacySensitive()
        .accessibilityHidden(phase != .active)
    }

    private func evidence(_ signals: [FinancialSignal], in report: FinancialAnalysis) -> some View {
        ForEach(signals, id: \.self) { signal in
            if let text = report.evidence(for: signal) {
                Text(text).font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                    .accessibilityIdentifier("finance.\(signal.rawValue)")
            }
        }
    }
}

/// A common drill-down into the existing ledger. No action here changes the journal.
struct AnalysisLink: View {
    private let title: String
    private let destination: LedgerDestination
    private let id: String

    init(_ title: String, to destination: LedgerDestination, id: String) {
        self.title = title
        self.destination = destination
        self.id = id
    }

    var body: some View {
        NavigationLink(value: destination) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .frame(minHeight: 44).contentShape(Rectangle())
            .foregroundStyle(FolioTheme.accent)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
