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
                    VStack(alignment: .leading, spacing: 16) {
                        WishComparison(wish: wish, snapshot: snapshot)
                    }
                    .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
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
                    Text("选择心愿").font(.subheadline.weight(.medium))
                    Spacer()
                    Picker("选择心愿", selection: Binding(get: { current.id }, set: { selectedID = $0 })) {
                        ForEach(wishes) { wish in
                            Text(wish.draft.name).tag(wish.id)
                        }
                    }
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
        Text("按今天购买试算。一次只看一个心愿，不会记账、释放预留或结束冷静期。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var inputs: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    FolioIconBadge(symbol: "heart.fill", color: FolioTheme.accent, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(wish.draft.name).font(.headline)
                        Text("目标 \(Yuan.format(wish.draft.targetFen)) · 已攒 \(Yuan.format(wish.reservedFen))")
                            .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if wish.cooling(at: Date()) {
                    Label("还在冷静期，可以先试算", systemImage: "hourglass").font(.footnote)
                        .foregroundStyle(.secondary).accessibilityIdentifier("impact.cooling")
                }
                FolioDivider(inset: 0)
                HStack(spacing: 6) {
                    Text("购买价格（元）")
                    Spacer()
                    TextField(
                        "目标价", text: $price, prompt: Text(Yuan.input(wish.draft.targetFen)).foregroundColor(.secondary)
                    )
                    .keyboardType(.decimalPad).monospacedDigit().focused($editing)
                    .fontWeight(.medium).padding(.horizontal, 10).frame(minHeight: 36)
                    .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: 10))
                    .multilineTextAlignment(.trailing).frame(maxWidth: 135)
                    .accessibilityLabel("试算价格").accessibilityIdentifier("impact.price")
                    if !price.isEmpty {
                        Button {
                            price = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .foregroundStyle(.secondary).accessibilityLabel("恢复目标价")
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
                    .labelsHidden().accessibilityLabel("付款方式").accessibilityIdentifier("impact.payment")
                }
                if snapshot.plan.livingCostFen != nil {
                    Toggle("计入今天的餐饮或交通", isOn: $living).accessibilityIdentifier("impact.living")
                }
            }
            .font(.subheadline)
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
        return FolioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("impact.outcome")
                Text(Yuan.format(amount))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(risk || amount < 0 ? FolioTheme.danger : FolioTheme.accent)
                    .accessibilityIdentifier("impact.amount")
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
                if let due = trial.dueOn {
                    LabeledContent("预计还款日", value: due).accessibilityIdentifier("impact.due")
                    if impact.futureUnreservedFen > 0 {
                        warning("还款日在本期之后，仍需另外准备 \(Yuan.format(impact.futureUnreservedFen))。")
                    } else if !after.window.includes(due) {
                        Text("还款日在本期之后，本次价款已全额计入还款预留。").foregroundStyle(.secondary)
                    }
                }
                if impact.appliedFen > 0 {
                    LabeledContent("使用已有预留", value: Yuan.format(impact.appliedFen))
                }
                if impact.releasedFen > 0 {
                    LabeledContent("低于预留，释放差额", value: Yuan.format(impact.releasedFen))
                }
                if payment == .cash {
                    Text("按全部可用现金试算，选具体账户可核对扣款余额。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
    }

    private func comparison(_ impact: WishImpact) -> some View {
        let before = impact.before
        let after = impact.after
        return FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(before.window.usesPayday ? "发薪前的变化" : "未来 30 天的变化").font(.headline)
                    Spacer()
                    Text("共 \(before.window.days) 天").font(.caption).foregroundStyle(.secondary)
                }
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        Text("本期").gridColumnAlignment(.leading)
                        Text("买前")
                        Text("买后")
                    }
                    .foregroundStyle(.secondary)
                    pair("扣完待付", before.finalCashFen, after.finalCashFen, "cash")
                    pair("可支配", before.discretionaryFen, after.discretionaryFen, "available")
                    pair("日均", before.dailyFen, after.dailyFen, "daily")
                    if before.livingCostFen != nil {
                        pair("留足生活费后", before.remainingFen, after.remainingFen, "surplus")
                    }
                }
                .font(.subheadline).monospacedDigit().frame(maxWidth: .infinity)
                if before.livingCostFen == nil {
                    Text("未设置生活费，日均金额尚未扣除日常开销。").font(.footnote).foregroundStyle(.secondary)
                }
                if impact.changesFirstShortDay, let previous = before.firstBudgetGapDay,
                    let next = after.firstBudgetGapDay
                {
                    Text("预算不足的日期从 \(previous) 提前到 \(next)。").font(.footnote).foregroundStyle(FolioTheme.warning)
                }
            }
        }
    }

    private func pair(_ label: String, _ before: Int64, _ after: Int64, _ id: String) -> some View {
        GridRow {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            Text(Yuan.format(before)).foregroundStyle(.secondary).accessibilityIdentifier("impact.before.\(id)")
            Text(Yuan.format(after)).fontWeight(.semibold).foregroundStyle(
                after < 0 ? FolioTheme.danger : Color.primary
            )
            .accessibilityIdentifier("impact.after.\(id)")
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle.fill").foregroundStyle(FolioTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}
