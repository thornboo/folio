import SwiftUI

struct PlanView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void

    private var plan: CashPlan { snapshot.plan }
    private var window: PlanningWindow { plan.window }

    var body: some View {
        let rows = Upcoming.timeline(plan)
        let current = rows.filter { window.includes($0.day) }
        let later = rows.filter { !window.includes($0.day) }
        List {
            summary
            if !hidden && !plan.gaps.isEmpty {
                Section("扣款账户余额不足") {
                    ForEach(plan.gaps) { gap in
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(gap.name) 还差 \(Yuan.format(gap.amountFen))").fontWeight(.medium)
                                Text("从 \(gap.firstShortDay) 起余额不足。上方差额是本期合计，不重复扣减。").font(.caption).foregroundStyle(
                                    .secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.planWarning)
                        }
                    }
                }
            }
            Section {
                Button {
                    present(.addBill)
                } label: {
                    Label("添加待付", systemImage: "plus.circle.fill")
                }.disabled(hidden).accessibilityIdentifier("plan.addBill")
                ForEach(current) { item in row(item) }
            } header: {
                Text("本期待付 · \(current.count) 笔")
            } footer: {
                if current.isEmpty {
                    Text("可以添加房租、订阅等固定支出。信用还款会从账本自动带入。")
                } else if plan.hasEstimates {
                    Text("未出账的还款日按账户设置估算，确认出账后按实际账单更新。")
                }
            }
            Section {
                NavigationLink(value: LedgerDestination.wishlist) {
                    HStack {
                        Label("心愿单", systemImage: "heart")
                        Spacer()
                        if plan.wishesFen > 0 {
                            Text("已攒 \(shown(plan.wishesFen))").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }.accessibilityIdentifier("plan.wishes")
            }
            if let projection = plan.projection {
                breakdown(projection)
            }
            if !later.isEmpty {
                Section {
                    ForEach(later) { item in row(item) }
                } header: {
                    Text("之后要付")
                } footer: {
                    Text("每项重复支出仅展示本期之后的下一笔。信用消费可按设置提前预留。")
                }
            }
            if let available = plan.projection?.availableToAllocateFen, let cost = plan.livingCostFen {
                Section {
                    line("剩余基本生活费", amount: cost)
                    line("还可额外安排", amount: available, emphasis: true)
                    if !hidden, let gap = plan.projection?.livingShortfallFen, gap > 0 {
                        Label("基本生活费还差 \(Yuan.format(gap))。", systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(Color.planWarning)
                    }
                } header: {
                    Text("额外安排")
                } footer: {
                    Text("从可支配金额中再留出基本生活费，未实际划拨资金。")
                }
            }
        }
        .navigationTitle("资金计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("设置") { present(.planningSettings) }
                .accessibilityIdentifier("plan.settings").disabled(hidden)
        }
    }

    private var summary: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(window.usesPayday ? "发薪前可支配" : "未来 30 天可支配")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let projection = plan.projection {
                    Text(shown(projection.discretionaryFen))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.45).monospacedDigit()
                        .accessibilityIdentifier("plan.discretionary").privacySensitive()
                    if !hidden && projection.discretionaryFen < 0 {
                        Text("有资金缺口，请核对待付和预留。").font(.subheadline).foregroundStyle(Color.planWarning)
                    } else {
                        Text("\(window.days) 天  ·  日均 \(shown(plan.dailyFen ?? 0))")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }
                } else {
                    Text(plan.issue?.errorDescription ?? "添加现金账户后开始计算。")
                        .foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
            if window.usesPayday {
                LabeledContent("下次发薪", value: window.endExclusive)
            } else {
                Button("设置发薪日") { present(.planningSettings) }.disabled(hidden)
            }
        } footer: {
            if hidden {
                Text("显示金额后可试算、修改设置和管理待付。")
            } else if window.expiredPayday {
                Text("上次填写的发薪日已过，已改看未来 30 天。")
            } else if window.usesPayday {
                Text("包含逾期款项，算到发薪日前一天。未到账的收入暂不计入。")
            } else {
                Text("从今天开始滚动计算，未到账的收入暂不计入。")
            }
        }
    }

    private func breakdown(_ result: SpendingPlan.Projection) -> some View {
        Section("金额明细") {
            if let cash = snapshot.cashFen { line("当前可用现金", amount: cash) }
            line("固定支出", amount: -plan.fixedPaymentsFen)
            line(plan.hasEstimates ? "本期还款（含预计）" : "本期还款", amount: -result.dueFen)
            line("预计现金余量", amount: result.projectedCashFen, emphasis: true)
            if result.extraDebtReserveFen > 0 {
                line("后续还款预留", amount: -result.extraDebtReserveFen)
            }
            if plan.wishesFen > 0 { line("心愿预留", amount: -plan.wishesFen) }
            line("应急金", amount: -plan.settings.emergencyFen)
            line("可支配金额", amount: result.discretionaryFen, emphasis: true)
        }
    }

    private func shown(_ value: Int64) -> String { hidden ? "••••••" : Yuan.format(value) }

    private func line(_ label: String, amount: Int64, emphasis: Bool = false) -> some View {
        LabeledContent {
            Text(shown(amount)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(emphasis ? Color.primary : Color.secondary).privacySensitive()
        } label: {
            Text(label)
        }
        .fontWeight(emphasis ? .semibold : .regular)
    }

    @ViewBuilder private func row(_ item: Upcoming) -> some View {
        switch item {
        case .bill(let bill):
            Button {
                present(.bill(bill))
            } label: {
                HStack {
                    description(item)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(hidden)
            .accessibilityIdentifier("plan.bill.\(bill.name)")
        case .debt(let payment):
            if snapshot.creditAccounts.contains(where: { $0.id == payment.creditID }) {
                let destination =
                    payment.statementID.map { LedgerDestination.statement(payment.creditID, $0) }
                    ?? .credit(payment.creditID)
                NavigationLink(value: destination) { description(item) }
                    .accessibilityIdentifier("plan.credit.\(payment.name)")
            } else {
                description(item)
            }
        }
    }

    private func description(_ item: Upcoming) -> some View {
        let overdue = item.day < window.today
        let day = item.day == window.today ? "今天" : item.day
        let payer = snapshot.accounts.first { $0.id == item.accountID }?.name
        return HStack(spacing: 12) {
            Image(systemName: item.symbol).foregroundStyle(.blue).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).lineLimit(2)
                Text([overdue ? "\(day) 已过计划日" : day, item.caption, payer].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(overdue ? Color.planWarning : .secondary)
            }
            Spacer(minLength: 4)
            Text(shown(item.amount)).monospacedDigit().fontWeight(.medium)
                .lineLimit(1).minimumScaleFactor(0.6).privacySensitive()
        }.padding(.vertical, 4)
    }
}

enum Upcoming: Identifiable {
    case bill(PlannedBill)
    case debt(CreditDue)

    static func timeline(_ plan: CashPlan) -> [Upcoming] {
        (plan.bills.map(Upcoming.bill) + plan.payments.map(Upcoming.debt))
            .sorted { ($0.day, $0.id) < ($1.day, $1.id) }
    }

    func timing(on today: String) -> String {
        let when = day == today ? "今天" : day
        switch self {
        case .bill: return day < today ? "\(day) 待核对" : "\(when) 待付"
        case .debt(let item):
            return item.estimated ? "\(when) 预计还款" : "\(when) 待还"
        }
    }

    var id: String {
        switch self {
        case .bill(let bill): "bill.\(bill.id)"
        case .debt(let debt): "debt.\(debt.id)"
        }
    }
    var day: String {
        switch self {
        case .bill(let bill): bill.dueOn
        case .debt(let debt): debt.dueOn
        }
    }
    var name: String {
        switch self {
        case .bill(let bill): bill.name
        case .debt(let debt): debt.name
        }
    }
    var accountID: String? {
        switch self {
        case .bill(let bill): bill.accountID
        case .debt(let debt): debt.payerID
        }
    }
    var amount: Int64 {
        switch self {
        case .bill(let bill): bill.amountFen
        case .debt(let debt): debt.amountFen
        }
    }
    var symbol: String {
        switch self {
        case .bill(let bill): bill.seriesID == nil ? "calendar" : "repeat"
        case .debt: "creditcard"
        }
    }
    var caption: String? {
        switch self {
        case .bill(let bill): bill.monthlyDay.map { "每月 \($0) 日" }
        case .debt(let debt): debt.estimated ? "预计还款" : "应还"
        }
    }
}

extension Color {
    static let planWarning = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark { return .systemOrange }
            return UIColor(red: 0.62, green: 0.25, blue: 0.02, alpha: 1)
        })
}
