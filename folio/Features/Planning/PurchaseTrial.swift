import SwiftUI

struct PurchaseTrial: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var amount = ""
    @State private var accountID = ""
    @State private var creating = false
    @State private var savedName: String?
    let snapshot: LedgerSnapshot

    private var credit: CreditAccount? { snapshot.creditAccounts.first { $0.id == accountID } }
    private var plan: CashPlan { snapshot.plan }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        AmountInput(text: $amount, id: "trial.amount").focused($focused)
                        if Yuan.parse(amount) == 0 {
                            Text("请输入大于零的金额。")
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.danger)
                        }
                        if !snapshot.creditAccounts.isEmpty {
                            Picker("付款方式", selection: $accountID) {
                                Text("现金或储蓄卡").tag("")
                                ForEach(snapshot.creditAccounts) { account in Text(account.name).tag(account.id) }
                            }
                            .accessibilityIdentifier("trial.method")
                            .onChange(of: accountID) { focused = false }
                        } else {
                            LabeledContent("付款方式", value: "现金或储蓄卡")
                                .foregroundStyle(FolioTheme.secondaryText)
                        }
                    } header: {
                        Text("打算花多少钱")
                    } footer: {
                        Text("按今天购买试算，关闭后不会记账。")
                    }
                    if let fen = Yuan.parse(amount), fen > 0 {
                        if let trial = try? plan.simulate(amountFen: fen, credit: credit) {
                            PurchaseImpact(plan: plan, trial: trial)
                        } else {
                            Text("暂时无法试算，请核对金额和资金计划。").foregroundStyle(FolioTheme.warning)
                        }
                        wishAction
                    } else if let current = plan.projection {
                        Section("当前余量") {
                            PlanValueLine("可支配", amount: Yuan.format(current.discretionaryFen), emphasis: true)
                            if current.discretionaryFen >= 0, let daily = plan.dailyFen {
                                PlanValueLine("日均可用", amount: Yuan.format(daily))
                            } else {
                                Text("待付和预留已超出余额。").foregroundStyle(FolioTheme.warning)
                            }
                        }
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .scrollDismissesKeyboard(.interactively)
            .privacySensitive()
            .navigationTitle("买前试算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("trial.done")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { focused = false }.accessibilityIdentifier("trial.keyboard")
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: amount) { savedName = nil }
        .sheet(isPresented: $creating) {
            WishEditor(initialFen: Yuan.parse(amount)) { savedName = $0 }
        }
    }

    private var wishAction: some View {
        Section {
            if let savedName {
                Label("「\(savedName)」已加入心愿单", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(FolioTheme.positive)
                    .accessibilityIdentifier("trial.saved")
            } else {
                Button {
                    focused = false
                    creating = true
                } label: {
                    Label("先加入心愿单", systemImage: "heart")
                        .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                        .font(FolioFont.headline)
                        .foregroundStyle(FolioTheme.accent)
                }
                .accessibilityIdentifier("trial.wish")
            }
        }
    }
}

struct PurchaseImpact: View {
    let plan: CashPlan
    let trial: CashPlan.Trial
    var impact: WishImpact?

    var body: some View {
        let after = trial.projection
        return Section {
            if let current = plan.projection {
                PurchaseComparison(rows: [
                    .init("可支配", current.discretionaryFen, after.discretionaryFen, "trial.before", "trial.left"),
                    .init("日均可用", current.discretionaryFen < 0 ? nil : plan.dailyFen,
                          after.discretionaryFen < 0 ? nil : trial.dailyFen, "trial.beforeDaily", "trial.daily")
                ])
                .padding(.vertical, 6)
            }
            if after.discretionaryFen < 0 {
                warning("购买后本期资金有缺口，无法安排日均开销。")
            }
            if let impact {
                if impact.appliedFen > 0 {
                    LabeledContent("动用心愿预留", value: Yuan.format(impact.appliedFen))
                }
                if impact.releasedFen > 0 {
                    LabeledContent("释放剩余预留", value: Yuan.format(impact.releasedFen))
                }
                if impact.additionalCashGapFen > 0, let day = impact.after.firstCashGapDay {
                    warning("\(day) 起现金预计不足，本次购买新增 \(Yuan.format(impact.additionalCashGapFen)) 现金缺口。")
                } else if impact.additionalGapFen > 0, let day = impact.after.firstBudgetGapDay {
                    warning("\(day) 起预算预计不足，本次购买新增 \(Yuan.format(impact.additionalGapFen)) 预算缺口。")
                }
            }
            if trial.insufficientCash { warning("超过当前可用现金余额。") }
            if trial.exceedsLimit { warning("超过该信用账户记录的可用额度。") }
            if let gap = trial.payerGap {
                warning("买后「\(gap.name)」还差 \(Yuan.format(gap.amountFen)) 才能覆盖本期待付。")
            }
            if let gap = after.livingShortfallFen, gap > 0 {
                warning("基本生活费还差 \(Yuan.format(gap))。")
            }
            if trial.cardCreditUsedFen > 0 {
                PlanValueLine("使用溢缴款", amount: Yuan.format(trial.cardCreditUsedFen))
            }
            if let due = trial.dueOn {
                LabeledContent("预计还款日", value: due)
                if !plan.window.includes(due) {
                    if let impact, impact.futureUnreservedFen > 0 {
                        warning("还款日在本期之后，仍需另外准备 \(Yuan.format(impact.futureUnreservedFen))。")
                    } else if impact == nil && !plan.settings.reserveFutureCredit {
                        warning("还款日在本期之后。本次试算未提前预留，届时需另备还款金。")
                    } else {
                        Text("还款日在本期之后。若今天购买，本期会留足这笔还款。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
            }
            PlanValueLine("买后扣完待付还剩", amount: Yuan.format(after.projectedCashFen))
            if let available = after.availableToAllocateFen {
                PlanValueLine("还可额外安排", amount: Yuan.format(available))
            }
        } header: {
            Text(plan.window.usesPayday ? "发薪前 · 剩余 \(plan.window.days) 天" : "未来 30 天")
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(FolioFont.detail)
            .foregroundStyle(FolioTheme.warning)
    }
}

/// The quick trial, wish checkout and extended forecast compare different metrics
/// but use the same reading order. Missing daily allowances are not zeroes.
struct PurchaseComparison: View {
    struct Row: Identifiable {
        let label: String
        let before: Int64?
        let after: Int64?
        let beforeID: String
        let id: String

        init(_ label: String, _ before: Int64?, _ after: Int64?, _ beforeID: String, _ afterID: String) {
            self.label = label
            self.before = before
            self.after = after
            self.beforeID = beforeID
            self.id = afterID
        }
    }

    let rows: [Row]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: FolioLayout.rowGap, verticalSpacing: FolioLayout.rowGap) {
                GridRow {
                    Text("本期").gridColumnAlignment(.leading)
                    Text("购买前")
                    Text("购买后")
                }
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.label).fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                        cell(row, after: false).fixedSize()
                        cell(row, after: true).fixedSize()
                    }
                }
            }
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.label).font(FolioFont.headline)
                        stacked(row, after: false)
                        stacked(row, after: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(FolioFont.detail)
        .monospacedDigit()
        .privacySensitive()
    }

    private func cell(_ row: Row, after: Bool) -> some View {
        let amount = after ? row.after : row.before
        return Text(amount.map(Yuan.format) ?? "—")
            .font(after ? FolioFont.amount : FolioFont.detail)
            .foregroundStyle((amount ?? 0) < 0 ? FolioTheme.warning : (after ? FolioTheme.text : FolioTheme.secondaryText))
            .accessibilityIdentifier(after ? row.id : row.beforeID)
            .accessibilityHint("\(after ? "购买后" : "购买前")\(row.label)")
    }

    private func stacked(_ row: Row, after: Bool) -> some View {
        let label = Text(after ? "购买后" : "购买前").foregroundStyle(FolioTheme.secondaryText)
        return ViewThatFits(in: .horizontal) {
            HStack {
                label.fixedSize()
                Spacer(minLength: 8)
                cell(row, after: after).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                ScrollView(.horizontal) { cell(row, after: after).fixedSize() }
            }
        }
    }
}
