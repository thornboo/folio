import SwiftUI

struct PlanView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void

    var body: some View {
        ScrollView {
            PlanContent(snapshot: snapshot, hidden: $hidden, present: present, onOpenWishes: nil)
                .frame(maxWidth: 640)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("资金计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("设置") { present(.planningSettings) }
                .accessibilityIdentifier("plan.settings")
        }
    }
}

struct PlanContent: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    let onOpenWishes: (() -> Void)?
    var showWishesShortcut: Bool = true
    @Environment(LedgerSession.self) private var ledger
    @State private var funding: FundingPresentation?

    private var plan: CashPlan { snapshot.plan }
    private var window: PlanningWindow { plan.window }

    var body: some View {
        let rows = Upcoming.timeline(plan)
        let current = rows.filter { window.includes($0.day) }
        let later = rows.filter { !window.includes($0.day) }

        VStack(alignment: .leading, spacing: 18) {
            heroCard
            if !hidden && !plan.gaps.isEmpty {
                gapsCard
            }
            upcomingCard(current: current)
            if let projection = plan.projection {
                funnelCard(projection)
            }
            if !later.isEmpty {
                laterCard(later: later)
            }
            if showWishesShortcut {
                wishesShortcutCard
            }
        }
        .sheet(item: $funding) { item in
            PersonalPlanView(item: item)
        }
    }

    private var heroCard: some View {
        FolioCard(padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(window.usesPayday ? "发薪前还能花" : "未来 30 天还能花")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    FolioHelpTip(
                        title: "计算周期说明",
                        message: window.usesPayday
                            ? "按当前已到账的现金起算，算到下次发薪日前一天（含已逾期款项）。未到账工资暂不提前计入。"
                            : "从今天起滚动查看未来 30 天的待付和预留，设置发薪日后可按工资周期规划。"
                    )
                }

                if let projection = plan.projection {
                    Text(shown(projection.discretionaryFen))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(!hidden && projection.discretionaryFen < 0 ? FolioTheme.warning : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .accessibilityIdentifier("plan.discretionary")
                        .privacySensitive()

                    if !hidden && projection.discretionaryFen < 0 {
                        Label("当前资金有缺口，建议核对待付和预留", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FolioTheme.warning)
                    } else {
                        Text("\(window.days) 天 · 日均可用 \(shown(plan.dailyFen ?? 0))")
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .privacySensitive()
                    }
                } else {
                    Text(plan.issue?.errorDescription ?? "添加现金账户后自动开始规划。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                FolioDivider(inset: 0)

                HStack(spacing: 10) {
                    if window.usesPayday {
                        Label("下次发薪 \(window.endExclusive)", systemImage: "calendar")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(FolioTheme.cardSecondary, in: Capsule())
                    } else {
                        Button {
                            present(.planningSettings)
                        } label: {
                            Label("设置发薪日", systemImage: "calendar.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FolioTheme.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(FolioTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if plan.projection != nil {
                        Button {
                            present(.trial)
                        } label: {
                            Label("买前试算", systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(FolioTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("plan.trial")
                    }
                }

                if !hidden, plan.projection != nil, !snapshot.accounts.isEmpty {
                    FolioDivider(inset: 0)
                    Button {
                        guard let key = ledger.analysisKey, key.revision == snapshot.revision else { return }
                        funding = FundingPresentation(key: key, intent: .balanced)
                    } label: {
                        HStack(spacing: 10) {
                            Label("个性化方案", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 0)
                            Text("算算还能存多少").font(.footnote).foregroundStyle(Color.secondary)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .foregroundStyle(FolioTheme.accent)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -6)
                    .accessibilityIdentifier("plan.personal")
                }

                if window.expiredPayday && !hidden {
                    Text("上次设置的发薪日已过，当前已自动切换为未来 30 天视图。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var gapsCard: some View {
        FolioCard(padding: 16, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Label("扣款账户余额提醒", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(FolioTheme.warning)
                ForEach(plan.gaps) { gap in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("「\(gap.name)」还差 \(Yuan.format(gap.amountFen))")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text("从 \(gap.firstShortDay) 起余额可能不足，记得提前转入。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func funnelCard(_ result: SpendingPlan.Projection) -> some View {
        let totalCash = max(snapshot.cashFen ?? 0, 1)
        let billsAndDebt = max(Int64(0), plan.fixedPaymentsFen + result.dueFen)
        let reserves = result.extraDebtReserveFen + plan.wishesFen + plan.settings.emergencyFen + plan.savingsFen
        let free = max(Int64(0), result.discretionaryFen)

        return FolioCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("资金分配一览")
                        .font(.headline.weight(.bold))
                    Spacer()
                    FolioHelpTip(
                        title: "钱是怎么算出来的",
                        message: "从可用现金中扣除固定待付、待还款和各项预留。已预留的钱转入储蓄卡时，只改变存放账户。"
                    )
                }

                if !hidden && (snapshot.cashFen ?? 0) > 0 {
                    VStack(spacing: 8) {
                        GeometryReader { proxy in
                            let billShare = min(1, Double(billsAndDebt) / Double(totalCash))
                            let reserveShare = min(max(0, 1 - billShare), Double(reserves) / Double(totalCash))
                            let freeShare = min(max(0, 1 - billShare - reserveShare), Double(free) / Double(totalCash))
                            HStack(spacing: 3) {
                                if billShare > 0.01 {
                                    Capsule().fill(Color(red: 0.96, green: 0.47, blue: 0.18))
                                        .frame(width: max(8, proxy.size.width * billShare - 3))
                                }
                                if reserveShare > 0.01 {
                                    Capsule().fill(Color(red: 0.55, green: 0.35, blue: 0.95))
                                        .frame(width: max(8, proxy.size.width * reserveShare - 3))
                                }
                                if freeShare > 0.01 {
                                    Capsule().fill(FolioTheme.positive)
                                        .frame(width: max(8, proxy.size.width * freeShare))
                                }
                            }
                        }
                        .frame(height: 10)

                        HStack(spacing: 14) {
                            legendDot("待付/还款", color: Color(red: 0.96, green: 0.47, blue: 0.18))
                            legendDot("各项预留", color: Color(red: 0.55, green: 0.35, blue: 0.95))
                            legendDot("自由支配", color: FolioTheme.positive)
                            Spacer()
                        }
                    }
                }

                VStack(spacing: 10) {
                    if let cash = snapshot.cashFen {
                        breakdownRow("当前可用现金", amount: cash)
                    }
                    if plan.fixedPaymentsFen > 0 {
                        breakdownRow("固定待付", amount: -plan.fixedPaymentsFen)
                    }
                    if result.dueFen > 0 {
                        breakdownRow(plan.hasEstimates ? "本期还款（含预计）" : "本期还款", amount: -result.dueFen)
                    }
                    FolioDivider(inset: 0)
                    breakdownRow("扣完待付还剩", amount: result.projectedCashFen, emphasis: true)
                    if result.extraDebtReserveFen > 0 {
                        breakdownRow("下期信用预留", amount: -result.extraDebtReserveFen)
                    }
                    if plan.savingsFen > 0 {
                        breakdownRow("储蓄预留", amount: -plan.savingsFen)
                            .accessibilityIdentifier("plan.savings")
                    }
                    if plan.wishesFen > 0 {
                        breakdownRow("心愿预留", amount: -plan.wishesFen)
                    }
                    if plan.settings.emergencyFen > 0 {
                        breakdownRow("应急金", amount: -plan.settings.emergencyFen)
                    }
                    FolioDivider(inset: 0)
                    breakdownRow(
                        "可自由支配",
                        amount: result.discretionaryFen,
                        emphasis: true,
                        tint: !hidden && result.discretionaryFen < 0 ? FolioTheme.warning : FolioTheme.accent
                    )
                }

                if let available = result.availableToAllocateFen, let cost = plan.livingCostFen {
                    VStack(spacing: 8) {
                        breakdownRow("剩余基本生活费", amount: cost)
                        breakdownRow("还可额外安排", amount: available, emphasis: true, tint: FolioTheme.positive)
                        if !hidden, let gap = result.livingShortfallFen, gap > 0 {
                            Label("基本生活费还差 \(Yuan.format(gap))。", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FolioTheme.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(
                        FolioTheme.cardSecondary,
                        in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
                }
            }
        }
    }

    private func legendDot(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func breakdownRow(_ label: String, amount: Int64, emphasis: Bool = false, tint: Color? = nil) -> some View {
        HStack {
            Text(label)
                .font(.subheadline.weight(emphasis ? .semibold : .regular))
                .foregroundStyle(emphasis ? .primary : .secondary)
            Spacer()
            Text(shown(amount))
                .font(.subheadline.weight(emphasis ? .bold : .medium))
                .monospacedDigit()
                .foregroundStyle(tint ?? (emphasis ? Color.primary : Color.secondary))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .privacySensitive()
        }
    }

    private func upcomingCard(current: [Upcoming]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("本期待付", subtitle: "\(current.count) 笔") {
                Button {
                    present(.addBill)
                } label: {
                    Label("添加待付", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(FolioTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.addBill")
            }

            if current.isEmpty {
                FolioCard(padding: 18, cornerRadius: 20) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "calendar.badge.checkmark", color: FolioTheme.positive, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("本期暂无待付账单")
                                .font(.subheadline.weight(.semibold))
                            Text("可添加房租、水电或订阅；信用卡还款会自动带入。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                FolioCard(padding: 6) {
                    VStack(spacing: 0) {
                        ForEach(Array(current.enumerated()), id: \.element.id) { index, item in
                            upcomingRow(item)
                            if index < current.count - 1 {
                                FolioDivider(inset: 62)
                            }
                        }
                    }
                }
            }
        }
    }

    private func laterCard(later: [Upcoming]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("之后要付", subtitle: "\(later.count) 笔")
            FolioCard(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(Array(later.enumerated()), id: \.element.id) { index, item in
                        upcomingRow(item)
                        if index < later.count - 1 {
                            FolioDivider(inset: 62)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var wishesShortcutCard: some View {
        let content = FolioCard(padding: 16, cornerRadius: 20) {
            HStack(spacing: 12) {
                FolioIconBadge(symbol: "heart.fill", color: Color(red: 0.92, green: 0.30, blue: 0.50), size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("心愿单").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(plan.wishesFen > 0 ? "已为心愿预留 \(shown(plan.wishesFen))" : "把想买的东西放进心愿单慢慢攒")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
            }
        }
        if let onOpenWishes {
            Button(action: onOpenWishes) { content }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.wishes")
        } else {
            NavigationLink(value: LedgerDestination.wishlist) { content }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.wishes")
        }
    }

    @ViewBuilder
    private func upcomingRow(_ item: Upcoming) -> some View {
        switch item {
        case .bill(let bill):
            Button {
                present(.bill(bill))
            } label: {
                HStack {
                    itemContent(item)
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("plan.bill.\(bill.name)")
        case .debt(let payment):
            if snapshot.creditAccounts.contains(where: { $0.id == payment.creditID }) {
                let destination =
                    payment.statementID.map { LedgerDestination.statement(payment.creditID, $0) }
                    ?? .credit(payment.creditID)
                NavigationLink(value: destination) {
                    HStack {
                        itemContent(item)
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.credit.\(payment.name)")
            } else {
                itemContent(item)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
    }

    private func itemContent(_ item: Upcoming) -> some View {
        let overdue = item.day < window.today
        let day = item.day == window.today ? "今天" : item.day
        let payer = snapshot.accounts.first { $0.id == item.accountID }?.name
        return HStack(spacing: 12) {
            FolioIconBadge(
                symbol: item.symbol,
                color: overdue ? FolioTheme.warning : FolioTheme.accent,
                size: 38
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text([overdue ? "\(day) 已过期" : day, item.caption, payer].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(overdue ? FolioTheme.warning : .secondary)
            }
            Spacer(minLength: 6)
            Text(shown(item.amount))
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .privacySensitive()
        }
    }

    private func shown(_ value: Int64) -> String { hidden ? "••••••" : Yuan.format(value) }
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
        case .debt: "creditcard.fill"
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
            return UIColor(red: 0.72, green: 0.31, blue: 0.04, alpha: 1)
        })
}
