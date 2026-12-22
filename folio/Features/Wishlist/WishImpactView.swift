import SwiftUI

struct WishImpactView: View {
    let snapshot: LedgerSnapshot
    let wishID: String
    @Binding var hidden: Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if phase != .active || hidden {
                Color.clear
            } else if let wish = snapshot.wishes.first(where: {
                $0.id == wishID && $0.status.isOpen && $0.purchaseID == nil
            }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                        WishComparison(wish: wish, snapshot: snapshot)
                    }
                    .frame(maxWidth: FolioLayout.maxContentWidth)
                    .padding(FolioLayout.pageInset)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            } else {
                ContentUnavailableView("该心愿已结束", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("购买影响").navigationBarTitleDisplayMode(.inline)
        .toolbar { CreditVisibilityButton(hidden: $hidden) }
        .folioCanvasBackground().privacySensitive().accessibilityHidden(phase != .active)
    }
}

struct WishImpactPanel: View {
    let snapshot: LedgerSnapshot
    let initial: Wish?
    @State private var selectedID: String?

    var body: some View {
        let wishes = snapshot.wishes.filter { $0.status.isOpen && $0.purchaseID == nil }.sorted(by: Wish.ordered)
        let current = wishes.first { $0.id == (selectedID ?? initial?.id) } ?? wishes.first
        if let current {
            if wishes.count > 1 {
                HStack {
                    Text("选择心愿").font(FolioFont.headline)
                    Spacer()
                    Picker("选择心愿", selection: Binding(get: { current.id }, set: { selectedID = $0 })) {
                        ForEach(wishes) { wish in
                            Text(wish.draft.name).tag(wish.id)
                        }
                    }
                    .frame(minHeight: FolioLayout.minHit)
                    .labelsHidden().accessibilityLabel("选择心愿").accessibilityIdentifier("impact.wish")
                }
                .padding(.horizontal, 4)
            }
            WishComparison(wish: current, snapshot: snapshot).id(current.id)
            AnalysisLink("查看心愿详情", to: .wish(current.id), id: "impact.detail")
        } else {
            ContentUnavailableView(
                "还没有待购买的心愿", systemImage: "heart",
                description: Text("把想买的东西加入心愿单，看看买后能花多少、会不会影响还款。"))
            AnalysisLink("前往心愿单", to: .wishlist, id: "impact.wishlist")
        }
    }
}

private struct WishComparison: View {
    let wish: Wish
    let snapshot: LedgerSnapshot
    @State private var payment = AgentScenario.Payment.cash
    @State private var price = ""
    @State private var living = false
    @FocusState private var editing: Bool

    private var amount: Int64 { price.isEmpty ? wish.draft.targetFen : (Yuan.parse(price) ?? 0) }

    var body: some View {
        inputs
        if amount > 0 {
            if let impact = try? WishImpact(
                wish: wish, in: snapshot, payment: payment,
                priceFen: amount, countsAsLiving: living && snapshot.plan.livingCostFen != nil)
            {
                result(impact)
                comparison(impact)
            } else {
                Label("暂时无法试算，请核对现金账户、还款日和资金计划。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(FolioTheme.warning)
            }
        } else {
            Text("请输入大于零的购买价格，最多两位小数。").foregroundStyle(FolioTheme.danger)
        }
        Text("按今天购买这一个心愿试算，不会记账、释放预留或结束冷静期。")
            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
    }

    private var inputs: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                HStack(spacing: FolioLayout.rowGap) {
                    FolioIconBadge(symbol: "heart.fill", color: FolioTheme.accent, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(wish.draft.name).font(FolioFont.headline)
                        Text("目标 \(Yuan.format(wish.draft.targetFen)) · 已存 \(Yuan.format(wish.reservedFen))")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText).monospacedDigit()
                    }
                }
                if wish.cooling(at: Date()) {
                    Label("还在冷静期，可以先试算", systemImage: "hourglass").font(FolioFont.detail)
                        .foregroundStyle(FolioTheme.warning).accessibilityIdentifier("impact.cooling")
                }
                FolioDivider(inset: 0)
                HStack(spacing: 6) {
                    Text("试算价（元）")
                    Spacer()
                    TextField(
                        "目标价", text: $price, prompt: Text(Yuan.input(wish.draft.targetFen)).foregroundColor(.secondary)
                    )
                    .keyboardType(.decimalPad).focused($editing)
                    .font(FolioFont.amount).padding(.horizontal, FolioLayout.rowGap)
                    .frame(minHeight: FolioLayout.minHit)
                    .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: FolioRadius.control))
                    .multilineTextAlignment(.trailing).frame(maxWidth: 180)
                    .accessibilityLabel("试算价格").accessibilityIdentifier("impact.price")
                    if !price.isEmpty {
                        Button {
                            price = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
                        }
                        .foregroundStyle(FolioTheme.secondaryText).accessibilityLabel("恢复目标价")
                        .accessibilityIdentifier("impact.reset")
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") { editing = false }.accessibilityIdentifier("impact.done")
                    }
                }
                HStack {
                    Text("付款方式")
                    Spacer()
                    Picker("付款方式", selection: $payment) {
                        Text("现金合计").tag(AgentScenario.Payment.cash)
                        ForEach(snapshot.accounts) { account in
                            Text(account.name).tag(AgentScenario.Payment.account(account.id))
                        }
                        ForEach(snapshot.creditAccounts) { card in
                            Text(card.name).tag(AgentScenario.Payment.credit(card.id))
                        }
                    }
                    .frame(minHeight: FolioLayout.minHit)
                    .labelsHidden().accessibilityLabel("付款方式").accessibilityIdentifier("impact.payment")
                }
                if snapshot.plan.livingCostFen != nil {
                    Toggle("计入今天的餐饮或交通", isOn: $living).accessibilityIdentifier("impact.living")
                }
            }
            .foregroundStyle(FolioTheme.text)
        }
    }

    private func result(_ impact: WishImpact) -> some View {
        let trial = impact.trial
        let after = impact.after
        let cashRisk = impact.additionalCashGapFen > 0
        let budgetRisk = impact.additionalGapFen > 0
        let risk = cashRisk || budgetRisk
        let amount =
            cashRisk ? impact.additionalCashGapFen : (budgetRisk ? impact.additionalGapFen : after.discretionaryFen)
        let title = cashRisk ? "新增现金缺口" : (budgetRisk ? "新增预算缺口" : "买后可支配")
        return FolioPlanSummary(
            title: title, amount: Yuan.format(amount), amountID: "impact.amount",
            tint: risk || amount < 0 ? FolioTheme.danger : FolioTheme.text,
            titleID: "impact.outcome"
        ) {
            Group {
                if trial.insufficientCash { warning("当前付款余额不足，以下按完成购买试算。") }
                if trial.exceedsLimit { warning("超过该信用账户的可用额度，以下按完成购买试算。") }
                if let day = after.firstCashGapDay {
                    warning("\(day) 起现金预计不足，买后本期累计差 \(Yuan.format(after.cashGapFen))。")
                }
                if let day = after.firstBudgetGapDay, after.budgetGapFen > after.cashGapFen {
                    let overlap = after.cashGapFen > 0 ? "已含现金缺口。" : ""
                    warning("\(day) 起预算预计不足，本期共差 \(Yuan.format(after.budgetGapFen))。\(overlap)")
                }
                if let gap = trial.payerGap {
                    warning(
                        "「\(gap.name)」本期扣款差 \(Yuan.format(gap.amountFen))，其中新增 \(Yuan.format(impact.additionalPayerGapFen))。"
                    )
                }
                if trial.cardCreditUsedFen > 0 {
                    LabeledContent("使用溢缴款", value: Yuan.format(trial.cardCreditUsedFen))
                }
                if let due = trial.dueOn {
                    LabeledContent("预计还款日", value: due).accessibilityIdentifier("impact.due")
                    if impact.futureUnreservedFen > 0 {
                        warning("还款日在本期之后，仍需另外准备 \(Yuan.format(impact.futureUnreservedFen))。")
                    } else if !after.window.includes(due) {
                        Text("还款日在本期之后。若今天购买，本期会留足这笔还款。").foregroundStyle(FolioTheme.secondaryText)
                    }
                }
                if impact.appliedFen > 0 {
                    LabeledContent("预计动用预留", value: Yuan.format(impact.appliedFen))
                }
                if impact.releasedFen > 0 {
                    LabeledContent("预计释放剩余预留", value: Yuan.format(impact.releasedFen))
                }
                if payment == .cash {
                    Text("按全部可用现金试算，选具体账户可核对扣款余额。").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .font(FolioFont.detail).monospacedDigit()
        }
    }

    private func comparison(_ impact: WishImpact) -> some View {
        let before = impact.before
        let after = impact.after
        return VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
            FolioSectionHeader(
                before.window.usesPayday ? "发薪前的变化" : "未来 30 天的变化",
                subtitle: "共 \(before.window.days) 天"
            )
            FolioCard {
                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                    PurchaseComparison(rows: comparisonRows(impact))
                    if before.livingCostFen == nil {
                        Text("尚未设置基本生活费，日均金额包含日常开销。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                    if impact.changesFirstShortDay, let previous = before.firstBudgetGapDay,
                        let next = after.firstBudgetGapDay
                    {
                        Text("预算不足的日期从 \(previous) 提前到 \(next)。")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                    }
                }
            }
        }
    }

    private func comparisonRows(_ impact: WishImpact) -> [PurchaseComparison.Row] {
        let before = impact.before
        let after = impact.after
        var rows: [PurchaseComparison.Row] = [
            .init("可支配", before.discretionaryFen, after.discretionaryFen, "impact.before.available", "impact.after.available"),
            .init("日均可用", before.discretionaryFen < 0 ? nil : before.dailyFen,
                  after.discretionaryFen < 0 ? nil : after.dailyFen, "impact.before.daily", "impact.after.daily"),
            .init("扣完待付", before.finalCashFen, after.finalCashFen, "impact.before.cash", "impact.after.cash")
        ]
        if before.livingCostFen != nil {
            rows.append(.init("留足生活费后", before.remainingFen, after.remainingFen, "impact.before.surplus", "impact.after.surplus"))
        }
        return rows
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle.fill").foregroundStyle(FolioTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}
