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
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let visible = !hidden && phase == .active
        let report = visible ? ledger.currentAnalysis : nil
        let signal = report?.signals.first { $0 != .payerGap && $0 != .repeatedSmall }
        let note = signal.flatMap { report?.headline(for: $0) }
        let urgent = signal == .cashGap || signal == .reserveGap || signal == .livingGap
        let tint = urgent ? FolioTheme.warning : FolioTheme.accent
        return FolioCard(padding: 14, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    open(signal?.page ?? .cash)
                } label: {
                    HStack(spacing: 12) {
                        FolioIconBadge(
                            symbol: urgent ? "calendar.badge.exclamationmark" : "chart.xyaxis.line",
                            color: tint, size: 38)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("财务分析").font(.subheadline.weight(.semibold))
                            Text(note ?? "资金预测 · 小额消费 · 心愿影响")
                                .font(.footnote).monospacedDigit()
                                .foregroundStyle(note == nil ? Color.secondary : tint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("home.analysis")
                if visible, let payer {
                    FolioDivider(inset: 0)
                    Button(action: paymentPlan) {
                        HStack(spacing: 12) {
                            Image(systemName: "creditcard.trianglebadge.exclamationmark").frame(width: 38)
                            Text("\(payer.name)扣款还差 \(Yuan.format(payer.amountFen))")
                                .font(.footnote.weight(.semibold)).monospacedDigit()
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .foregroundStyle(FolioTheme.warning)
                        .frame(minHeight: 36).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("home.gap")
                }
            }
            .buttonStyle(.plain)
            .multilineTextAlignment(.leading)
        }
        .privacySensitive()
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
            if phase == .active, !hidden, let report = ledger.currentAnalysis, report.signals.count >= 2 {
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
