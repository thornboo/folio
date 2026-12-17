import SwiftUI

struct CashForecastView: View {
    let report: FinancialAnalysis
    let snapshot: LedgerSnapshot

    private var plan: CashPlan { snapshot.plan }

    var body: some View {
        if let value = report.forecast {
            overview(value)
            if !report.payerGaps.isEmpty { payerWarnings }
            budget(value)
            timeline(value)
        } else {
            FolioCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("暂时无法预测", systemImage: "calendar.badge.exclamationmark").font(.headline)
                    Text(
                        snapshot.accounts.isEmpty
                            ? "还没有现金类账户。添加银行卡、现金或钱包余额后才能计算资金缺口。"
                            : "请先核对待付日期、欠款和账户余额，再查看预测。"
                    )
                    .foregroundStyle(.secondary).font(.subheadline)
                }
            }
        }
        AnalysisLink("查看资金计划与待付", to: .plan, id: "finance.plan")
        if !snapshot.imports.pending.isEmpty {
            AnalysisLink("核对 \(snapshot.imports.pending.count) 笔待确认流水", to: .imports, id: "finance.imports")
        }
        Text("按当前账本计算，不预支未来收入。待确认流水和未登记的开销尚未计入，实际扣款请以账单为准。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func overview(_ value: CashForecast) -> some View {
        let short = value.cashGapFen > 0
        let window = value.window
        let period = window.usesPayday ? "发薪前" : "未来 30 天"
        return FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(period + (short ? "预计现金缺口" : "扣完待付预计还剩"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    FolioHelpTip(
                        title: "现金预测", message: "从已扣除冻结款的现金余额出发，按到期日扣除已登记的待付和还款。逾期未付从今天计算。图中不扣预留和生活费，这两项在下方单独核算。")
                }
                Text(Yuan.format(short ? value.cashGapFen : value.finalCashFen))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(short ? FolioTheme.danger : Color.primary)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    .accessibilityIdentifier("forecast.cash")
                if let day = value.firstCashGapDay {
                    Label("\(day) 起现金预计不足", systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.danger)
                        .accessibilityIdentifier("forecast.firstCash")
                }
                if value.days.count > 1 {
                    CashTrajectory(forecast: value)
                        .frame(height: 84)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                    HStack {
                        Text("今天")
                        Spacer()
                        Text("\(window.endExclusive) 前")
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                } else if let day = value.days.first, value.committedFen > 0 {
                    coverage(day, forecast: value)
                }
                HStack(alignment: .top) {
                    metric("当前可用现金", value.openingCashFen, id: "forecast.opening", alignment: .leading)
                    Spacer(minLength: 12)
                    metric(
                        value.hasEstimates ? "本期待付 · 含预估" : "本期待付", value.committedFen, id: "forecast.due",
                        alignment: .trailing
                    )
                    .multilineTextAlignment(.trailing)
                }
                FolioDivider(inset: 0)
                Text(
                    "\(window.today) 起 · 共 \(window.days) 天 · 不含 \(window.endExclusive)\(window.usesPayday ? " 发薪日" : "")"
                )
                .font(.caption).foregroundStyle(.secondary)
                if window.expiredPayday {
                    Text("上次设置的发薪日已过，暂按未来 30 天计算。")
                        .font(.footnote).foregroundStyle(FolioTheme.warning)
                }
            }
        }
    }

    private func coverage(_ day: CashForecast.Day, forecast: CashForecast) -> some View {
        let cash = max(0, forecast.openingCashFen)
        let short = cash < day.dueFen
        let fraction = Double(min(cash, day.dueFen)) / Double(max(cash, day.dueFen))
        let percent: String
        if fraction > 0 && fraction < 0.001 {
            percent = "<0.1%"
        } else if cash != day.dueFen && fraction > 0.999 {
            percent = ">99.9%"
        } else {
            percent = fraction.formatted(.percent.precision(.fractionLength(0...1)))
        }
        let name = day.items.count == 1 ? day.items[0].name : "\(day.items.count) 笔待付"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(day.day == forecast.window.today ? "今天" : day.day) · \(name)").lineLimit(2)
                Spacer(minLength: 0)
                Text(short ? "可覆盖 \(percent)" : "占现金 \(percent)").fontWeight(.medium)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.caption).foregroundStyle(.secondary)
            FolioProgressBar(fraction: fraction, tint: short ? FolioTheme.warning : FolioTheme.accent)
        }
        .padding(.vertical, 4)
    }

    private func metric(_ title: String, _ amount: Int64, id: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Yuan.format(amount)).font(.subheadline.bold()).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.55).accessibilityIdentifier(id)
        }
    }

    private var payerWarnings: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("扣款账户余额不足", systemImage: "creditcard.trianglebadge.exclamationmark")
                    .font(.headline).foregroundStyle(FolioTheme.warning)
                ForEach(report.payerGaps) { gap in
                    LabeledContent {
                        Text("差 \(Yuan.format(gap.amountFen))").monospacedDigit()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(gap.name).fontWeight(.medium)
                            Text("\(max(report.key.day, gap.firstShortDay)) 起预计不足")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                }
                Text("按各账户的可用余额核对指定扣款。这部分已计入待付，无需再从总现金扣除。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func budget(_ value: CashForecast) -> some View {
        let short = value.budgetGapFen > 0
        return FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                FolioSectionHeader("预留和生活费")
                if value.protectedFen > 0 {
                    row("扣完待付", value.finalCashFen)
                    DisclosureGroup {
                        if plan.settings.emergencyFen > 0 { row("应急金", plan.settings.emergencyFen) }
                        if plan.savingsFen > 0 { row("储蓄", plan.savingsFen) }
                        if plan.wishesFen > 0 { row("心愿", plan.wishesFen) }
                        if let amount = plan.projection?.extraDebtReserveFen, amount > 0 { row("后续还款", amount) }
                    } label: {
                        row("已预留", -value.protectedFen)
                    }
                }
                if value.livingCostFen != nil {
                    row("本期可支配", value.discretionaryFen)
                }
                if let living = value.livingCostFen {
                    row("还需生活费", -living)
                } else {
                    Text("尚未设置生活费，未估算未来的日常开销。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                FolioDivider(inset: 0)
                LabeledContent(short ? "本期预算缺口" : (value.livingCostFen == nil ? "预留后余额" : "可额外安排")) {
                    Text(Yuan.format(short ? value.budgetGapFen : value.remainingFen))
                        .foregroundStyle(short ? FolioTheme.warning : FolioTheme.accent)
                        .monospacedDigit().accessibilityIdentifier("forecast.remaining")
                }
                .font(.headline)
                if let day = value.firstBudgetGapDay {
                    Text("\(day) 起预计无法覆盖全部安排。\(value.cashGapFen > 0 ? "预算缺口已包含现金缺口，两者不用相加。" : "请核对预留和生活费设置。")")
                        .font(.footnote).foregroundStyle(FolioTheme.warning)
                        .accessibilityIdentifier("forecast.firstBudget")
                }
            }
        }
    }

    private func row(_ title: String, _ amount: Int64) -> some View {
        LabeledContent(title) {
            Text(Yuan.format(amount)).monospacedDigit().foregroundStyle(.primary)
        }.font(.subheadline)
    }

    @ViewBuilder private func timeline(_ value: CashForecast) -> some View {
        if value.days.isEmpty {
            Text("本期没有登记待付或还款。").font(.subheadline).foregroundStyle(.secondary)
        } else {
            FolioSectionHeader("待付时间线", subtitle: "只看现金变动")
            LazyVStack(spacing: 12) {
                ForEach(value.days) { day in
                    FolioCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(day.day == value.window.today ? "今天" : day.day).fontWeight(.semibold)
                                Spacer()
                                Text(Yuan.format(-day.dueFen)).fontWeight(.semibold).monospacedDigit()
                            }
                            ForEach(day.items) { item in
                                LabeledContent {
                                    Text(Yuan.format(item.amountFen)).monospacedDigit()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name)
                                        if item.dueOn < value.window.today {
                                            Text("原定 \(item.dueOn) · 待核对")
                                                .font(.caption).foregroundStyle(FolioTheme.warning)
                                        }
                                        if item.estimated { Text("预计还款").font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                            }
                            FolioDivider(inset: 0)
                            LabeledContent("扣款后现金", value: Yuan.format(day.balanceFen))
                                .foregroundStyle(day.balanceFen < 0 ? FolioTheme.danger : Color.secondary)
                                .monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                }
            }
            .accessibilityIdentifier("forecast.timeline")
        }
    }
}

/// A step is an actual scheduled outflow. Horizontal spacing reflects elapsed days,
/// including intervening days without a payment. All calculations above stay in integer fen.
private struct CashTrajectory: View {
    let forecast: CashForecast

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let points = points(width: width, height: height)
            let tint = forecast.cashGapFen > 0 ? FolioTheme.danger : FolioTheme.accent
            let line = Path { path in
                for (index, point) in points.enumerated() {
                    if index == 0 {
                        path.move(to: point)
                    } else {
                        path.addLine(to: CGPoint(x: point.x, y: points[index - 1].y))
                        path.addLine(to: point)
                    }
                }
            }
            let area = Path { path in
                path = line
                path.addLine(to: CGPoint(x: width, y: height))
                path.addLine(to: CGPoint(x: 0, y: height))
                path.closeSubpath()
            }
            area.fill(
                LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            if forecast.openingCashFen > 0 && forecast.finalCashFen < 0 {
                let zero = 5 + (height - 10) * CGFloat(forecast.openingCashFen) / CGFloat(forecast.committedFen)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: zero))
                    path.addLine(to: CGPoint(x: width, y: zero))
                }
                .stroke(.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            line.stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            ForEach(points.indices.dropFirst().dropLast(), id: \.self) { index in
                Circle().fill(tint).frame(width: 7, height: 7).position(points[index])
            }
        }
    }

    private func points(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard let start = CreditCycle.date(forecast.window.today, timeZone: .gmt) else { return [] }
        let top = max(0, forecast.openingCashFen)
        let bottom = min(0, forecast.finalCashFen)
        let span = CGFloat(max(1, top - bottom))
        func level(_ amount: Int64) -> CGFloat {
            5 + (height - 10) * CGFloat(top - amount) / span
        }
        var points = [CGPoint(x: 0, y: level(forecast.openingCashFen))]
        for day in forecast.days {
            guard let date = CreditCycle.date(day.day, timeZone: .gmt) else { continue }
            let elapsed = date.timeIntervalSince(start) / 86_400
            let x = width * (CGFloat(elapsed) + 0.5) / CGFloat(forecast.window.days)
            points.append(CGPoint(x: x, y: level(day.balanceFen)))
        }
        points.append(CGPoint(x: width, y: points.last?.y ?? 5))
        return points
    }
}
