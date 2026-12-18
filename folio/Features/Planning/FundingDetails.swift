import SwiftUI

struct FundingSplit: View {
    let plan: FundingPlan
    let total: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if total > 0 {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        FolioTheme.accent.frame(width: geometry.size.width * CGFloat(plan.spendingFen) / CGFloat(total))
                        FolioTheme.positive.frame(
                            width: geometry.size.width * CGFloat(plan.savingsFen) / CGFloat(total))
                        Color.indigo
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10).accessibilityHidden(true)
            }
            line("可花（含基本生活费）", plan.spendingFen, FolioTheme.accent, "spend")
            if plan.savingsFen > 0 || plan.wishesFen == 0 {
                line("新增储蓄", plan.savingsFen, FolioTheme.positive, "save")
            }
            if plan.wishesFen > 0 {
                line("新增心愿预留", plan.wishesFen, .indigo, "wish")
            }
        }
    }

    private func line(_ label: String, _ fen: Int64, _ color: Color, _ id: String) -> some View {
        LabeledContent {
            Text(Yuan.format(fen)).fontWeight(.semibold).foregroundStyle(.primary).monospacedDigit()
        } label: {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(label).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline).accessibilityElement(children: .combine)
        .accessibilityIdentifier("funding.split.\(id)")
    }
}

struct FundingDetails: View {
    let plan: FundingPlan
    let basis: FundingBasis
    private var forecast: CashForecast { basis.forecast }

    var body: some View {
        if plan.estimated || plan.pendingCount > 0 || plan.budgetGapFen > 0 || !plan.strained.isEmpty {
            cautions
        }
        habits(basis.pace)
        FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                heading("可支配金额怎么算", "equal.circle")
                row("可用现金", forecast.openingCashFen)
                if forecast.committedFen > 0 { row("到期账单和还款", -forecast.committedFen) }
                if forecast.protectedFen > 0 { row("已有预留", -forecast.protectedFen) }
                FolioDivider(inset: 0)
                row("本期可支配", forecast.discretionaryFen, emphasis: true)
                if let floor = forecast.livingCostFen {
                    row("其中还需留给生活费", floor)
                }
                if let ceiling = plan.maximumFen {
                    row("最多还可分配", ceiling)
                }
                if basis.spentToday > 0 {
                    note("今天已花 \(Yuan.format(basis.spentToday))。餐饮和交通可抵扣今天的基本生活费。")
                }
                if forecast.protectedFen > 0 {
                    DisclosureGroup("查看已有预留") {
                        VStack(spacing: 10) {
                            row("应急金", basis.cashPlan.settings.emergencyFen)
                            row("已存", basis.cashPlan.savingsFen)
                            row("心愿", basis.cashPlan.wishesFen)
                            row("后续还款", basis.cashPlan.projection?.extraDebtReserveFen ?? 0)
                        }.padding(.top, 8)
                    }.font(.subheadline.weight(.medium))
                }
            }
        }
        if !forecast.days.isEmpty {
            FolioCard {
                VStack(alignment: .leading, spacing: 12) {
                    heading("接下来要付", "calendar")
                    ForEach(forecast.days.prefix(3)) { day in
                        row("\(day.day)\(day.hasEstimates ? " · 含预估" : "")", day.dueFen, emphasis: true)
                        note(
                            day.items.prefix(3).map(\.name).joined(separator: "、")
                                + (day.items.count > 3 ? " 等 \(day.items.count) 笔" : ""))
                    }
                    note("以上金额已从可支配中扣除。逾期未付的款项列在今天。")
                }
            }
        }
    }

    private var cautions: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 11) {
                heading("先核对这些", "exclamationmark.circle")
                if let date = forecast.firstBudgetGapDay {
                    note("按已知待付、预留和生活费，\(date) 起可能不足。本期共差 \(Yuan.format(plan.budgetGapFen))。")
                }
                if let date = forecast.firstCashGapDay {
                    note("只看现金和到期款项，\(date) 起也会不足，差 \(Yuan.format(plan.cashGapFen))。这部分已包含在总缺口中。")
                }
                ForEach(plan.strained) { card in
                    note(
                        "\(card.name) 从 \(card.firstShortDay ?? plan.window.today) 起可能不足，本期合计还差 \(Yuan.format(card.shortfallFen))。"
                    )
                }
                if plan.pendingCount > 0 { note("先到「账单」核对 \(plan.pendingCount) 笔待确认记录，避免高估可用现金。") }
                if plan.needsLivingCost { note("基本生活费还没设置，暂不建议新增预留。") }
                if plan.shortOfRequestFen > 0 && plan.budgetGapFen == 0 {
                    note("按这个条件还差 \(Yuan.format(plan.shortOfRequestFen))。试算不会占用已存金额或应急金。")
                }
                if plan.estimated { note("有未出账的预估还款，出账后请再核对。") }
            }
        }
    }

    private func habits(_ pace: SpendingPace) -> some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                heading("你的消费习惯", "chart.bar.xaxis")
                if let daily = pace.dailyFen {
                    row("近 \(pace.days) 天日均", daily, emphasis: true)
                    if let reduction = plan.reductionFen, reduction > 0, plan.canAllocate {
                        Text("按这份方案，每天需比近期少花约 \(Yuan.format(reduction))。")
                            .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let name = pace.topCategory { row("花得最多 · \(name)", pace.categoryFen) }
                if let merchant = pace.frequentMerchant {
                    row("常见小额 · \(merchant) × \(pace.merchantCount)", pace.merchantFen)
                }
                if pace.dailyFen == nil {
                    note("近期记录还少。记满一周、至少有 3 天消费后，就能按日常花销估算储蓄。")
                }
                if pace.expenseCount > 0 {
                    note(
                        "截至昨天，\(pace.days) 天中有 \(pace.activeDays) 天记了 \(pace.expenseCount) 笔日常消费。已扣退款，排除关联的计划账单和心愿购买。漏记会影响估算。"
                    )
                }
            }
        }
    }

    private func heading(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: String, _ amount: Int64, emphasis: Bool = false) -> some View {
        LabeledContent {
            Text(Yuan.format(amount)).fontWeight(emphasis ? .bold : .medium)
                .foregroundStyle(.primary).monospacedDigit()
        } label: {
            Text(verbatim: title).foregroundStyle(emphasis ? Color.primary : Color.secondary)
        }
        .font(.subheadline).accessibilityElement(children: .combine)
    }

    private func note(_ message: String) -> some View {
        Text(verbatim: message).font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
