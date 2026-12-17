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
                        if !snapshot.creditAccounts.isEmpty {
                            Picker("付款方式", selection: $accountID) {
                                Text("现金或储蓄卡").tag("")
                                ForEach(snapshot.creditAccounts) { account in Text(account.name).tag(account.id) }
                            }
                            .accessibilityIdentifier("trial.method")
                            .onChange(of: accountID) { focused = false }
                        }
                    } header: {
                        Text("打算花多少钱")
                    } footer: {
                        Text("只做买前测算，关闭后不会记账。")
                    }
                    if let fen = Yuan.parse(amount), fen > 0 {
                        if let trial = try? plan.simulate(amountFen: fen, credit: credit) {
                            PurchaseImpact(plan: plan, trial: trial)
                        } else {
                            Text("暂时无法试算，请核对金额和资金计划。").foregroundStyle(.secondary)
                        }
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
                                    Label("先放进心愿单，冷静一下", systemImage: "heart.fill")
                                        .foregroundStyle(Color(red: 0.92, green: 0.30, blue: 0.50))
                                        .fontWeight(.semibold)
                                }
                                .accessibilityIdentifier("trial.wish")
                            }
                        }
                    } else if let current = plan.projection {
                        Section("当前余量") {
                            LabeledContent("可自由支配", value: Yuan.format(current.discretionaryFen))
                            if let daily = plan.dailyFen { LabeledContent("日均可用", value: Yuan.format(daily)) }
                        }
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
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
}

struct PurchaseImpact: View {
    let plan: CashPlan
    let trial: CashPlan.Trial
    var impact: WishImpact?

    var body: some View {
        let after = trial.projection
        let deficit = after.discretionaryFen < 0
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(deficit ? "买后会有资金缺口" : "买后还能花")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(Yuan.format(after.discretionaryFen))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(deficit ? FolioTheme.warning : FolioTheme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .accessibilityIdentifier("trial.left")
                if !deficit {
                    Text("剩余 \(plan.window.days) 天 · 日均 \(Yuan.format(trial.dailyFen))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("trial.daily")
                }
            }
            .padding(.vertical, 5)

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
            if let due = trial.dueOn {
                LabeledContent("预计还款日", value: due)
                if !plan.window.includes(due) {
                    if let impact {
                        if impact.futureUnreservedFen > 0 {
                            warning("还款日在本期之后，仍需另外准备 \(Yuan.format(impact.futureUnreservedFen))。")
                        } else {
                            Text("还款日在本期之后，本次价款已全额计入还款预留。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if !plan.settings.reserveFutureCredit {
                        warning("还款日在本期之后，当前未开启提前预留，下期记得留足还款金。")
                    }
                }
            }
            if let previous = plan.projection {
                LabeledContent("买前还能花", value: Yuan.format(previous.discretionaryFen))
            }
            LabeledContent("买后扣完待付还剩", value: Yuan.format(after.projectedCashFen))
            if let available = after.availableToAllocateFen {
                LabeledContent("还可额外安排", value: Yuan.format(available))
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(FolioTheme.warning)
    }
}
