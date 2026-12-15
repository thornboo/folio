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
                    Text("想花多少钱")
                } footer: {
                    Text("仅用于试算，关闭后不记录这笔消费。")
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
                                .foregroundStyle(.secondary).accessibilityIdentifier("trial.saved")
                        } else {
                            Button {
                                focused = false
                                creating = true
                            } label: {
                                Label("先放进心愿单", systemImage: "heart")
                            }.accessibilityIdentifier("trial.wish")
                        }
                    }
                } else if let current = plan.projection {
                    Section("当前计划") {
                        LabeledContent("可支配金额", value: Yuan.format(current.discretionaryFen))
                        if let daily = plan.dailyFen { LabeledContent("日均可用", value: Yuan.format(daily)) }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("试算一笔").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("trial.done")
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
    var wishSavings: Int64 = 0

    var body: some View {
        let after = trial.projection
        let deficit = after.discretionaryFen < 0
        return Section {
            VStack(alignment: .leading, spacing: 7) {
                Text(deficit ? "买后有资金缺口" : "买后可支配").font(.subheadline).foregroundStyle(.secondary)
                Text(Yuan.format(after.discretionaryFen))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                    .foregroundStyle(deficit ? Color.planWarning : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.45).accessibilityIdentifier("trial.left")
                if !deficit {
                    Text("剩余 \(plan.window.days) 天  ·  日均 \(Yuan.format(trial.dailyFen))")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("trial.daily")
                }
            }.padding(.vertical, 5)
            if wishSavings > 0 {
                LabeledContent("释放心愿预留", value: Yuan.format(wishSavings))
            }
            if trial.insufficientCash { warning("这笔金额超过可用余额。") }
            if trial.exceedsLimit { warning("这笔金额超过该账户记录的可用额度。") }
            if let gap = trial.payerGap {
                warning("买后本期扣款账户「\(gap.name)」还差 \(Yuan.format(gap.amountFen))。")
            }
            if let gap = after.livingShortfallFen, gap > 0 {
                warning("基本生活费还差 \(Yuan.format(gap))。")
            }
            if let due = trial.dueOn {
                LabeledContent("预计还款日", value: due)
                if !plan.window.includes(due) && !plan.settings.reserveFutureCredit {
                    warning(
                        wishSavings > 0
                            ? "还款日在本期之后，已攒的钱优先留作还款。未覆盖的本金仍需偿还。"
                            : "还款日在本期之后，当前设置不会提前预留。这笔钱以后仍需偿还。")
                }
            }
            if let previous = plan.projection {
                LabeledContent("购买前可支配", value: Yuan.format(previous.discretionaryFen))
            }
            LabeledContent("买后预计现金余量", value: Yuan.format(after.projectedCashFen))
            if let available = after.availableToAllocateFen {
                LabeledContent("还可额外安排", value: Yuan.format(available))
            }
        } footer: {
            if let day = trial.dueOn {
                if plan.window.includes(day) {
                    Text("这笔消费预计在本期偿还，已计入本期还款。")
                } else if plan.settings.reserveFutureCredit {
                    Text("还款日在本期之后，已提前留出这笔钱。实际还款日以出账为准。")
                }
            } else {
                Text("按今天从可用现金中支付全款计算。")
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Color.planWarning)
    }
}
