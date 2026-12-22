import SwiftUI

struct CashOutlookLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool

    var body: some View {
        NavigationLink(value: LedgerDestination.outlook(90)) {
            FolioLedgerLine(symbol: "chart.xyaxis.line", tint: FolioTheme.accent, disclosure: true) {
                Text("现金流预测").font(FolioFont.headline)
                Text("收支、资金缺口与还款压力")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                if !hidden && snapshot.accounts.isEmpty {
                    Text("待开账").font(FolioFont.detail)
                } else {
                    Text("30 / 60 / 90 天").font(FolioFont.detail)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan.outlook")
    }
}

struct CashOutlookView: View {
    let snapshot: LedgerSnapshot
    @State private var days: Int
    @State private var includeVariable = false
    @State private var result: (Key, CashOutlook?)?

    private struct Key: Equatable {
        let revision: UUID
        let days: Int
        let includeVariable: Bool
    }

    init(snapshot: LedgerSnapshot, days: Int) {
        self.snapshot = snapshot
        _days = State(initialValue: days)
    }

    var body: some View {
        let key = Key(revision: snapshot.revision, days: days, includeVariable: includeVariable)
        List {
            Picker("预测范围", selection: $days) {
                ForEach(CashOutlook.horizons, id: \.self) { Text("\($0) 天").tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("outlook.days")
            if let result, result.0 == key {
                if let outlook = result.1 {
                    summary(outlook)
                    warnings(outlook)
                    repayments(outlook)
                    Section("个性化资金规划 · 本机分析") {
                        ForEach(outlook.guidance.indices, id: \.self) { i in
                            Text(outlook.guidance[i]).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    breakdown(outlook)
                } else {
                    ContentUnavailableView(
                        "暂时无法预测", systemImage: "calendar.badge.exclamationmark",
                        description: Text(snapshot.accounts.isEmpty ? "请先添加现金账户。" : "请核对余额、账单和还款计划。"))
                }
            } else {
                ProgressView("正在计算收支")
            }
        }
        .navigationTitle("现金流预测")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task(id: key) {
            let outlook = await Self.calculate(snapshot, key: key)
            if !Task.isCancelled { result = (key, outlook) }
        }
    }

    private nonisolated static func calculate(_ snapshot: LedgerSnapshot, key: Key) async -> CashOutlook? {
        try? CashOutlook(snapshot: snapshot, days: key.days, includeVariable: key.includeVariable)
    }

    @ViewBuilder private func summary(_ report: CashOutlook) -> some View {
        Section {
            amount("期初现金", report.openingCashFen)
            amount("预计固定收入", report.regularIncomeFen)
            if report.variableIncomeFen > 0 {
                Toggle("计入浮动收入 \(Yuan.format(report.variableIncomeFen))", isOn: $includeVariable)
                    .accessibilityIdentifier("outlook.variable")
            }
            amount("待付账单", report.billsFen)
            amount("应还款", report.repaymentsFen)
            if let living = report.livingCostFen {
                amount("剩余生活费", living)
            } else {
                LabeledContent("生活费", value: "未设置，未计入")
            }
            amount("预计期末现金", report.closingCashFen)
            amount("届时仍需预留", report.protectedFen)
            amount("预计剩余", report.remainingFen).font(FolioFont.headline)
                .accessibilityIdentifier("outlook.remaining")
        } header: {
            Text("\(snapshot.plan.window.today) 至 \(report.endOn)")
        } footer: {
            Text("同日先扣款再收款。收入到账前不会增加首页可支配金额。预留包括应急金、储蓄、心愿和未释放的还款预留。")
        }
        if report.unconfirmedIncomeCount > 0 {
            Section {
                Text("有 \(report.unconfirmedIncomeCount) 笔收入已过期或可能记过，暂未计入。请到「收入计划」核对。")
                    .foregroundStyle(FolioTheme.warning)
            }
        }
    }

    private func warnings(_ report: CashOutlook) -> some View {
        Section {
            gap("现金缺口", first: report.firstCashGapDay, peak: report.cashGapFen)
            gap("预算缺口", first: report.firstBudgetGapDay, peak: report.budgetGapFen)
            ForEach(report.payerGaps) { payer in
                gap(payer.name, first: payer.firstShortDay, peak: payer.amountFen)
            }
            if report.totalIncomeFen > 0 {
                DisclosureGroup("如果预计收入都推迟到期末以后") {
                    amount("仅靠现有现金的期末余额", report.closingWithoutReceiptsFen)
                    LabeledContent("首次现金不足", value: report.firstGapWithoutReceipts ?? "预计无缺口")
                }
            }
        } header: {
            Text("资金预警")
        } footer: {
            Text("现金缺口按实际可用现金和预计收支计算。预算缺口还考虑预留。单个账户仅计算已指定账户的收付，几种缺口可能重叠。")
        }
    }

    private func repayments(_ report: CashOutlook) -> some View {
        Section {
            if let start = report.peakStart, let end = report.peakEnd {
                if report.pressureHigh {
                    Label("还款压力较大", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(FolioTheme.warning)
                }
                amount("应还合计", report.repaymentsFen)
                LabeledContent("占同期预计固定收入", value: report.repaymentRatio.map { "\($0)%" } ?? "无法计算")
                LabeledContent("还款高峰", value: "\(start) 至 \(end)")
                amount("高峰期应还", report.peakRepaymentFen)
            } else {
                Text("这段时间没有已排期的还款。")
            }
        } header: {
            Text("还款压力")
        } footer: {
            Text("从今天起每 30 天分一段。还款超过同期预计固定收入，或还款日预算或扣款账户不足时提醒。未出账金额可能变化。")
        }
    }

    @ViewBuilder private func breakdown(_ report: CashOutlook) -> some View {
        Section("每 30 天收支") {
            ForEach(report.periods) { period in
                DisclosureGroup("\(period.id) 至 \(period.end)") {
                    amount("预计固定收入", period.regularFen)
                    if period.variableFen > 0 { amount("预计浮动收入", period.variableFen) }
                    amount("账单", period.billsFen)
                    amount("还款", period.repaymentsFen)
                    if report.livingCostFen != nil { amount("生活费", period.livingFen) }
                    amount("期末现金", period.closingFen)
                    amount("扣除预留后", period.remainingFen)
                }
            }
        }
        Section {
            ForEach(report.timeline) { day in
                if !day.events.isEmpty || day.id == report.firstCashGapDay || day.id == report.firstBudgetGapDay {
                    DisclosureGroup {
                        ForEach(day.events) { item in
                            VStack(alignment: .leading) {
                                LabeledContent(
                                    item.name, value: (item.isReceipt ? "+" : "−") + Yuan.format(item.amountFen))
                                Text(eventLabel(item, on: day.id))
                                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            }
                        }
                        if day.livingFen > 0 { amount("生活费", day.livingFen) }
                        amount("日内最低现金", day.lowCashFen)
                        amount("扣除预留后最低", day.lowBudgetFen)
                    } label: {
                        amount(day.id, day.closingFen)
                    }
                }
            }
        } header: {
            Text("收付日与日末现金")
        } footer: {
            Text("逾期待付和还款归到今天。已扣除的冻结款不会重复扣减。")
        }
    }

    private func eventLabel(_ item: CashOutlook.Event, on day: String) -> String {
        var text =
            switch item.kind {
            case .regularIncome: "预计固定收入"
            case .variableIncome: "预计浮动收入"
            case .bill: "待付账单"
            case .repayment: item.estimated ? "预计还款" : "还款"
            }
        if item.dueOn < day { text += " · 原定 \(item.dueOn)" }
        if let id = item.accountID, let account = snapshot.accounts.first(where: { $0.id == id }) {
            text += " · \(account.name)"
        }
        return text
    }

    private func amount(_ label: String, _ fen: Int64) -> some View {
        LabeledContent(label) {
            Text(Yuan.format(fen)).monospacedDigit()
                .foregroundStyle(fen < 0 ? FolioTheme.warning : Color.primary)
        }
    }

    private func gap(_ label: String, first: String?, peak: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(label, value: first == nil ? "预计无缺口" : "最多差 \(Yuan.format(peak))")
            if let first {
                Text("\(first) 首次出现").font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
            }
        }
    }
}
