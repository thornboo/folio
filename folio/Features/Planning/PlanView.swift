import SwiftUI

struct PlanView: View {
    @Environment(\.horizontalSizeClass) private var widthClass
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void

    var body: some View {
        ScrollView {
            PlanContent(snapshot: snapshot, hidden: $hidden, present: present)
                .frame(maxWidth: FolioLayout.maxContentWidth)
                .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
                .padding(.vertical, FolioLayout.cardInset)
                .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("资金计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("计划设置", systemImage: "gearshape") { present(.planningSettings) }
                .accessibilityIdentifier("plan.settings")
            Button("添加待付", systemImage: "plus") { present(.addBill) }
                .accessibilityIdentifier("plan.addBill")
        }
    }
}

struct PlanContent: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    var openSegment: ((PlanSegment) -> Void)? = nil

    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var funding: FundingPresentation?
    @State private var showingCalculation = false
    @State private var showAllPayments = false

    private var plan: CashPlan { snapshot.plan }
    private var window: PlanningWindow { plan.window }

    var body: some View {
        let rows = Upcoming.timeline(plan)
        let current = rows.filter { window.includes($0.day) }
        let later = rows.filter { !window.includes($0.day) }

        VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
            if let result = plan.projection, !snapshot.accounts.isEmpty {
                summary(result)
            } else {
                missingBalance
            }
            if !hidden && !plan.gaps.isEmpty {
                gaps
            }
            payments(current, thisPeriod: true)
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    IncomePlansLink(snapshot: snapshot, hidden: hidden) { present(.account(.bank)) }
                    FolioDivider()
                    CashOutlookLink(snapshot: snapshot, hidden: hidden)
                    FolioDivider()
                    BudgetLink(snapshot: snapshot, hidden: hidden)
                    FolioDivider()
                    SubscriptionLink(snapshot: snapshot, hidden: hidden)
                }
                .padding(.horizontal, FolioLayout.cardInset)
                .padding(.vertical, 4)
            }
            if let result = plan.projection {
                reserves(result)
                if let available = result.availableToAllocateFen, let cost = plan.livingCostFen {
                    livingCosts(cost: cost, available: available, gap: result.livingShortfallFen)
                }
            }
            if !later.isEmpty {
                payments(later, thisPeriod: false)
            }
            if openSegment == nil && (plan.wishesFen == 0 || plan.projection == nil) {
                NavigationLink(value: LedgerDestination.wishlist) {
                    Label("查看心愿单", systemImage: "heart")
                        .font(FolioFont.headline)
                        .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                }
                .accessibilityIdentifier("plan.wishes")
            }
        }
        .sheet(item: $funding) { item in
            PersonalPlanView(item: item)
        }
        .sheet(isPresented: $showingCalculation) {
            AmountVisibilityGate { PlanCalculation(plan: plan) }
        }
    }

    private func summary(_ result: SpendingPlan.Projection) -> some View {
        let deficit = !hidden && result.discretionaryFen < 0
        let estimated = !hidden && ledger.acceptsShares && ledger.reconciliationStatus(for: snapshot).estimated
        let period = window.usesPayday ? "发薪前" : "未来 30 天"
        return FolioPlanSummary(
            title: period + (estimated ? "预计可支配" : "可支配"),
            amount: hidden ? "••••••" : Yuan.format(result.discretionaryFen),
            amountID: "plan.discretionary", tint: deficit ? FolioTheme.warning : FolioTheme.text,
            details: { showingCalculation = true }
        ) {
            VStack(alignment: .leading, spacing: 6) {
                if deficit {
                    Label(result.projectedCashFen < 0 ? "现金不足以覆盖本期待付" : "扣除预留后，本期资金有缺口",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(FolioTheme.warning)
                } else if let daily = plan.dailyFen {
                    let pace = Text("剩余 \(window.days) 天 · 日均 \(shown(daily))")
                        .font(FolioFont.headline)
                        .accessibilityIdentifier("plan.daily")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            pace.fixedSize()
                            Spacer(minLength: 0)
                            payday.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            pace
                            payday
                        }
                    }
                }
                let caption = !hidden && result.projectedCashFen < 0 ? "扣款后预计余额" : "扣完待付还剩"
                Text("\(caption) \(shown(result.projectedCashFen))")
                    .foregroundStyle(FolioTheme.secondaryText)
                    .accessibilityIdentifier("plan.projected")
                if estimated {
                    Text("如有未记支出，实际可用金额可能更低")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
                if window.expiredPayday && !hidden {
                    Text("上次发薪日已过，已改按未来 30 天规划。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .font(FolioFont.detail)
            .monospacedDigit()
            .privacySensitive()
            .fixedSize(horizontal: false, vertical: true)

            FolioDivider(inset: 0)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button { present(.trial) } label: {
                    Label("买前试算", systemImage: "plus.forwardslash.minus")
                        .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("plan.trial")
                if !hidden {
                    if !typeSize.isAccessibilitySize { Divider().frame(height: 20) }
                    Button {
                        guard let key = ledger.analysisKey, key.revision == snapshot.revision else { return }
                        funding = FundingPresentation(key: key, intent: .balanced)
                    } label: {
                        Label("个性化方案", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("算算还能存多少")
                    .accessibilityIdentifier("plan.personal")
                }
            }
            .buttonStyle(.plain)
            .font(FolioFont.detail.weight(.semibold))
            .foregroundStyle(FolioTheme.accent)
            .padding(.vertical, -8)
        }
    }

    @ViewBuilder private var payday: some View {
        if window.usesPayday {
            let day = CreditCycle.date(window.endExclusive)
            let date = day?.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
            Text("\(window.days <= 365 ? date ?? window.endExclusive : window.endExclusive)发薪")
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
        } else {
            Button { present(.planningSettings) } label: {
                Text("设置发薪日")
                    .font(FolioFont.detail.weight(.medium)).foregroundStyle(FolioTheme.accent)
                    .frame(minHeight: FolioLayout.minHit).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -10)
            .accessibilityIdentifier("plan.payday")
        }
    }

    private var missingBalance: some View {
        let needsAccount = snapshot.accounts.isEmpty
        return FolioCard(padding: FolioLayout.heroInset) {
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                Text(needsAccount ? "从添加现金账户开始" : "资金计划待核对")
                    .font(FolioFont.section)
                    .accessibilityIdentifier("plan.discretionary")
                Text(plan.issue?.errorDescription ?? "添加银行卡或现金账户后，就能计算这段时间还能花多少。")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                Button(needsAccount ? "添加账户" : "核对计划设置") {
                    present(needsAccount ? .account(.bank) : .planningSettings)
                }
                .buttonStyle(FolioPrimaryActionStyle())
                .accessibilityIdentifier("plan.resolve")
            }
        }
    }

    private var gaps: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                Label("扣款账户余额不足", systemImage: "exclamationmark.triangle")
                    .font(FolioFont.headline).foregroundStyle(FolioTheme.warning)
                ForEach(plan.gaps) { gap in
                    Text("\(gap.name) 从 \(gap.firstShortDay) 起可能不足，本期还差 \(Yuan.format(gap.amountFen))。")
                        .font(FolioFont.detail).monospacedDigit().privacySensitive()
                }
            }
        }
    }

    private func payments(_ rows: [Upcoming], thisPeriod: Bool) -> some View {
        // Keep overdue items and today's payments visible even in a long list.
        let limit = thisPeriod ? max(3, rows.prefix { $0.day <= window.today }.count) : rows.count
        let visible = rows.prefix(showAllPayments ? rows.count : limit)
        return VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader(thisPeriod ? "本期待付" : "之后要付") {
                if thisPeriod, let result = plan.projection {
                    total(plan.fixedPaymentsFen + result.dueFen, id: "plan.due")
                } else {
                    Text("\(rows.count) 笔").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .padding(.horizontal, 4)

            if rows.isEmpty {
                Button { present(.addBill) } label: {
                    FolioCard {
                        HStack(spacing: FolioLayout.rowGap) {
                            FolioIconBadge(symbol: "calendar.badge.plus", color: FolioTheme.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("本期暂无待付").font(FolioFont.headline).foregroundStyle(FolioTheme.text)
                                Text("添加房租、水电费或订阅").font(FolioFont.detail)
                                    .foregroundStyle(FolioTheme.accent)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.firstBill")
            } else {
                FolioCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(visible) { item in
                            if item.id != rows.first?.id { FolioDivider() }
                            paymentRow(item)
                        }
                        if rows.count > limit {
                            FolioDivider(inset: 0)
                            Button { showAllPayments.toggle() } label: {
                                Label(showAllPayments ? "收起" : "查看全部 \(rows.count) 笔",
                                      systemImage: showAllPayments ? "chevron.up" : "chevron.down")
                                    .font(FolioFont.detail.weight(.medium)).foregroundStyle(FolioTheme.accent)
                                    .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("plan.allPayments")
                        }
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                }
            }
            if !thisPeriod {
                Text("这些款项不计入本期待付，已提前留出的还款金列在「已预留」中。")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder private func paymentRow(_ item: Upcoming) -> some View {
        switch item {
        case .bill(let bill):
            Button { present(.bill(bill)) } label: { paymentLine(item) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.bill.\(bill.name)")
        case .debt(let payment):
            if let id = payment.planID {
                NavigationLink(value: LedgerDestination.financingPlan(id)) { paymentLine(item) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plan.financing.\(payment.name)")
            } else if snapshot.creditAccounts.contains(where: { $0.id == payment.creditID }) {
                let destination = payment.statementID.map { LedgerDestination.statement(payment.creditID, $0) }
                    ?? .credit(payment.creditID)
                NavigationLink(value: destination) { paymentLine(item) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("plan.credit.\(payment.name)")
            } else {
                paymentLine(item, disclosure: false)
            }
        }
    }

    private func paymentLine(_ item: Upcoming, disclosure: Bool = true) -> some View {
        let overdue = item.day < window.today
        let payer = snapshot.accounts.first { $0.id == item.accountID }?.name
        let subtitle = [dueDate(item.day), item.caption, payer].compactMap { $0 }.joined(separator: " · ")
        return FolioLedgerLine(
            symbol: item.symbol, tint: overdue ? FolioTheme.warning : FolioTheme.accent, disclosure: disclosure
        ) {
            Text(item.name).font(FolioFont.headline)
            Text(subtitle)
                .font(FolioFont.caption)
                .foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
        } value: {
            FolioLedgerAmount(shown(item.amount)).font(FolioFont.amount)
        }
    }

    private func dueDate(_ day: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(window.today, timeZone: .gmt),
              let end = CreditCycle.date(day, timeZone: .gmt),
              let delta = calendar.dateComponents([.day], from: start, to: end).day
        else { return day }
        let date = calendar.dateComponents([.month, .day], from: end)
        guard let month = date.month, let number = date.day else { return day }
        let stamp = day.prefix(4) == window.today.prefix(4) ? "\(month)月\(number)日" : day
        switch delta {
        case ..<0: return "已逾期 · \(stamp)"
        case 0: return "今天"
        case 1: return "明天 · \(stamp)"
        case 2...30: return "\(delta) 天后 · \(stamp)"
        default: return stamp
        }
    }

    private func reserves(_ result: SpendingPlan.Projection) -> some View {
        let reserved = result.projectedCashFen - result.discretionaryFen
        return VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader("已预留") {
                total(reserved, id: "plan.reserved")
            }
            .padding(.horizontal, 4)
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    if reserved == 0 || plan.settings.emergencyFen > 0 {
                        Button { present(.planningSettings) } label: {
                            reserveLine("应急金", symbol: "shield", amount: plan.settings.emergencyFen,
                                        note: reserved == 0 ? "设置应急金，为意外支出留点余地" : "暂不用于日常开销")
                        }
                        .accessibilityIdentifier("plan.emergencyReserve")
                    }
                    if result.extraDebtReserveFen > 0 {
                        if plan.settings.emergencyFen > 0 { FolioDivider() }
                        if snapshot.financingPlans.contains(where: {
                            $0.kind == .borrow && !$0.isPaid && $0.terms.firstDueOn == nil
                        }) {
                            NavigationLink(value: LedgerDestination.financing(nil)) {
                                reserveLine(
                                    "后续还款预留", symbol: "creditcard", amount: result.extraDebtReserveFen,
                                    note: "含未约定还款日的借款，已为其全额预留")
                            }
                            .accessibilityIdentifier("plan.undatedBorrowing")
                        } else {
                            reserveLine(
                                "后续还款预留", symbol: "creditcard", amount: result.extraDebtReserveFen,
                                note: "还款日在本期之后", disclosure: false)
                        }
                    }
                    if plan.savingsFen > 0 {
                        if plan.settings.emergencyFen > 0 || result.extraDebtReserveFen > 0 { FolioDivider() }
                        if let openSegment {
                            Button { openSegment(.savings) } label: { savingsLine(disclosure: true) }
                                .accessibilityIdentifier("plan.savings")
                        } else {
                            savingsLine(disclosure: false)
                        }
                    }
                    if plan.wishesFen > 0 {
                        if reserved > plan.wishesFen { FolioDivider() }
                        Group {
                            if let openSegment {
                                Button { openSegment(.wishes) } label: { wishLine }
                            } else {
                                NavigationLink(value: LedgerDestination.wishlist) { wishLine }
                            }
                        }
                        .accessibilityIdentifier("plan.wishes")
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, FolioLayout.cardInset)
            }
        }
    }

    private func savingsLine(disclosure: Bool) -> some View {
        let accounts = snapshot.accounts.filter { snapshot.savings.reservedFen(in: $0.id) > 0 }
        let note: String
        if !hidden, let first = accounts.first {
            note = accounts.count == 1 ? "存放在\(first.name)" : "分布在 \(accounts.count) 个账户"
        } else {
            note = "查看储蓄目标与存取记录"
        }
        return reserveLine("储蓄预留", symbol: "banknote", amount: plan.savingsFen, note: note, disclosure: disclosure)
    }

    private var wishLine: some View {
        reserveLine("心愿预留", symbol: "heart", amount: plan.wishesFen, note: "查看心愿与购买进度")
    }

    private func reserveLine(_ title: String, symbol: String, amount: Int64, note: String, disclosure: Bool = true)
        -> some View
    {
        FolioLedgerLine(symbol: symbol, tint: FolioTheme.accent, disclosure: disclosure) {
            Text(title).font(FolioFont.headline)
            Text(note).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
        } value: {
            FolioLedgerAmount(shown(amount)).font(FolioFont.amount)
        }
    }

    private func livingCosts(cost: Int64, available: Int64, gap: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader("日常开销").padding(.horizontal, 4)
            FolioCard {
                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                    PlanValueLine("剩余基本生活费", amount: shown(cost))
                    PlanValueLine("还可额外安排", amount: shown(available), emphasis: true)
                    if !hidden, let gap, gap > 0 {
                        Label("基本生活费还差 \(Yuan.format(gap))。", systemImage: "exclamationmark.triangle")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.warning).privacySensitive()
                    } else {
                        Text("生活费已包含在可支配金额内。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
            }
        }
    }

    private func total(_ amount: Int64, id: String) -> some View {
        FolioLedgerAmount(shown(amount))
            .font(FolioFont.detail.weight(.medium)).foregroundStyle(FolioTheme.secondaryText)
            .accessibilityIdentifier(id)
    }

    private func shown(_ value: Int64) -> String { hidden ? "••••" : Yuan.format(value) }
}

private struct PlanCalculation: View {
    @Environment(\.dismiss) private var dismiss
    let plan: CashPlan

    var body: some View {
        NavigationStack {
            ScrollView {
                if let result = plan.projection, let cash = plan.cashFen {
                    VStack(alignment: .leading, spacing: FolioLayout.cardInset) {
                        Text(plan.window.usesPayday
                             ? "下次发薪日 \(plan.window.endExclusive)，本期算到发薪前一天。未到账的工资暂不计入。"
                             : "从今天起滚动计算未来 30 天。未到账的收入暂不计入。")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                        FolioCard {
                            VStack(spacing: FolioLayout.rowGap) {
                                PlanValueLine("当前可用现金", amount: Yuan.format(cash))
                                PlanValueLine("固定待付", amount: Yuan.format(-plan.fixedPaymentsFen))
                                PlanValueLine(plan.hasEstimates ? "本期还款（含预计）" : "本期还款",
                                              amount: Yuan.format(-result.dueFen))
                                FolioDivider(inset: 0)
                                PlanValueLine("扣完待付还剩", amount: Yuan.format(result.projectedCashFen), emphasis: true)
                                if plan.settings.emergencyFen > 0 {
                                    PlanValueLine("应急金", amount: Yuan.format(-plan.settings.emergencyFen))
                                }
                                if result.extraDebtReserveFen > 0 {
                                    PlanValueLine("后续还款预留", amount: Yuan.format(-result.extraDebtReserveFen))
                                }
                                if plan.savingsFen > 0 {
                                    PlanValueLine("储蓄预留", amount: Yuan.format(-plan.savingsFen))
                                }
                                if plan.wishesFen > 0 {
                                    PlanValueLine("心愿预留", amount: Yuan.format(-plan.wishesFen))
                                }
                                FolioDivider(inset: 0)
                                PlanValueLine("可支配", amount: Yuan.format(result.discretionaryFen), emphasis: true)
                                    .foregroundStyle(result.discretionaryFen < 0 ? FolioTheme.warning : FolioTheme.text)
                            }
                        }
                        Text("已到期但还没付的款项也算在本期。把已预留的钱转入储蓄卡，只改变存放账户，不会重复扣减。")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    }
                    .frame(maxWidth: FolioLayout.maxContentWidth)
                    .padding(FolioLayout.cardInset)
                }
            }
            .folioCanvasBackground()
            .navigationTitle("可支配金额明细")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("plan.calculation.done")
                }
            }
        }
    }
}

struct PlanValueLine: View {
    let title: String
    let amount: String
    let emphasis: Bool

    init(_ title: String, amount: String, emphasis: Bool = false) {
        self.title = title
        self.amount = amount
        self.emphasis = emphasis
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: FolioLayout.rowGap) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                Text(amount).fixedSize().monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                FolioLedgerAmount(amount)
            }
        }
        .font(emphasis ? FolioFont.headline : FolioFont.detail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
        .accessibilityElement(children: .combine)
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
        case .debt: "creditcard.fill"
        }
    }
    var caption: String? {
        switch self {
        case .bill(let bill): bill.repeatCaption
        case .debt(let debt): debt.estimated ? "预计还款" : "应还"
        }
    }
}

extension Color {
    static let planWarning = FolioTheme.warning
}
