import SwiftUI

struct CreditAccountView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    let card: CreditAccount
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    private var today: String { BusinessDay.local(Date()) }
    private var alreadyClosed: Bool { (card.statements.first?.closesOn ?? "") >= today }

    var body: some View {
        let unpaid = card.statements.filter { !$0.isPaid }.sorted { $0.dueOn < $1.dueOn }
        let settled = card.statements.filter(\.isPaid)
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                summary
                CreditGroup(title: "待还账单", items: unpaid, unit: "期") { statement($0) }
                CreditGroup(title: "未出账明细", items: Array(card.unbilled.reversed()), unit: "笔") { item in
                    CreditItemRow(
                        item: item, hidden: hidden,
                        entry: snapshot.entries.first { $0.id == item.id }, present: present)
                }
                CreditGroup(
                    title: settled.contains { $0.financedFen > 0 } ? "已处理账单" : "已结清账单",
                    items: settled, unit: "期"
                ) { statement($0) }
                accountInfo
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            NavigationLink("对账", value: LedgerDestination.balance(card.id))
                .accessibilityIdentifier("credit.balance")
            Button("设置") { present(.settings(card.id)) }
                .accessibilityIdentifier("credit.settings")
        }
    }

    private var summary: some View {
        FolioPlanSummary(
            title: "总欠款", amount: hidden ? "••••••" : Yuan.format(card.outstandingFen), amountID: "credit.total"
        ) {
            FolioAmountPair(
                leftTitle: "未出账", leftValue: hidden ? "••••••" : Yuan.format(card.unbilledFen),
                leftID: "credit.total.left",
                rightTitle: "已出账待还", rightValue: hidden ? "••••••" : Yuan.format(card.billedFen),
                rightID: "credit.total.right")
            if !hidden && card.installmentFen > 0 {
                PlanValueLine("分期未还本金", amount: Yuan.format(card.installmentFen))
                    .accessibilityIdentifier("credit.installment")
            }
            if !hidden && card.creditBalanceFen > 0 {
                PlanValueLine("溢缴款", amount: Yuan.format(card.creditBalanceFen))
                Text("仅抵扣本账户消费，不计入可用现金。")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
            if !hidden && card.heldFen > 0 {
                PlanValueLine("冻结及待结算", amount: Yuan.format(card.heldFen))
                    .accessibilityIdentifier("credit.held")
                Text("这部分金额已占用额度，尚未计入总欠款。")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
            if !hidden, let limit = card.limitFen, let available = card.availableFen {
                creditLimit(limit, available: available)
            }
            let closingDay = card.suggestedClosingDay
            let layout =
                typeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: FolioLayout.rowGap))
            layout {
                Button {
                    present(.record(card.id))
                } label: {
                    Label("记消费", systemImage: "plus")
                        .font(FolioFont.headline)
                        .foregroundStyle(FolioTheme.onAccentSoft)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: FolioLayout.minActionHeight)
                        .background(FolioTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("credit.purchase")

                if closingDay != nil {
                    Button(card.unbilled.isEmpty ? "补录抵扣前的账单" : "核对出账") { present(.close(card.id)) }
                        .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                        .disabled(alreadyClosed)
                        .accessibilityIdentifier("credit.close")
                }
            }
            if let day = closingDay, !card.unbilled.isEmpty {
                if alreadyClosed {
                    Text("今天已出账，剩下的消费可在下一期核对。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } else if !hidden {
                    Text(day > today ? "预计 \(day) 出账，以平台实际账单为准。" : "预计出账日 \(day)，可核对平台账单。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            FinancingCenterLink(snapshot: snapshot, hidden: hidden, cardID: card.id)
        }
    }

    private func creditLimit(_ limit: Int64, available: Int64) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if limit > 0 {
                let ratio = Double(limit - available) / Double(limit)
                FolioProgressBar(
                    fraction: ratio, tint: ratio > 0.85 ? FolioTheme.warning : FolioTheme.accent, height: 6)
            }
            let left = Text("可用额度 \(Yuan.format(available))")
            let right = Text("总额度 \(Yuan.format(limit))")
            ViewThatFits(in: .horizontal) {
                HStack {
                    left.fixedSize()
                    Spacer(minLength: 8)
                    right.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    left
                    right
                }
            }
            if card.overLimitFen > 0 {
                Label("超出额度 \(Yuan.format(card.overLimitFen))", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(FolioTheme.warning)
            }
        }
        .font(FolioFont.caption).monospacedDigit()
        .foregroundStyle(FolioTheme.secondaryText)
        .privacySensitive()
    }

    private func statement(_ bill: CreditStatement) -> some View {
        let overdue = bill.isOverdue(on: today)
        let tint = bill.isPaid ? FolioTheme.positive : (overdue ? FolioTheme.warning : FolioTheme.accent)
        return NavigationLink(value: LedgerDestination.statement(card.id, bill.id)) {
            FolioLedgerLine(
                symbol: bill.isPaid ? "checkmark.circle" : "doc.text", tint: tint, disclosure: true
            ) {
                Text("\(bill.closesOn) 账单").font(FolioFont.headline)
                Text("还款日 \(bill.dueOn)")
                    .font(FolioFont.caption).foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(hidden ? "••••••" : Yuan.format(bill.isPaid ? bill.amountFen : bill.remainingFen))
                    .font(FolioFont.amount)
                StatementStatus(bill: bill)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(bill.isPaid ? "statement.paid" : "statement.open")
    }

    private var accountInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader("账户信息").padding(.horizontal, 4)
            FolioCard {
                VStack(spacing: FolioLayout.rowGap) {
                    LabeledContent("账单日", value: "每月 \(card.statementDay) 日")
                    FolioDivider(inset: 0)
                    LabeledContent("还款日", value: "每月 \(card.paymentDay) 日")
                    FolioDivider(inset: 0)
                    LabeledContent("默认还款账户", value: snapshot.accounts.first { $0.id == card.payFromID }?.name ?? "每次选择")
                    FolioDivider(inset: 0)
                    FundCenterLink(snapshot: snapshot, hidden: hidden, accountID: card.id)
                    FolioDivider(inset: 0)
                    NavigationLink(value: LedgerDestination.history(.account(card.id))) {
                        HStack {
                            Text("查看全部流水").fontWeight(.semibold)
                            Spacer()
                            Image(systemName: "chevron.right").font(FolioFont.caption.bold()).accessibilityHidden(true)
                        }
                        .foregroundStyle(FolioTheme.accent)
                        .frame(minHeight: FolioLayout.minHit).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("credit.history")
                }
                .font(FolioFont.detail)
            }
        }
    }
}

struct CreditVisibilityButton: View {
    @Binding var hidden: Bool
    var body: some View {
        Button {
            hidden.toggle()
        } label: {
            Image(systemName: hidden ? "eye.slash" : "eye")
        }
        .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
        .accessibilityIdentifier("credit.mask")
    }
}

struct StatementStatus: View {
    let bill: CreditStatement

    var body: some View {
        let overdue = bill.isOverdue(on: BusinessDay.local(Date()))
        let color = bill.isPaid ? FolioTheme.positive : (overdue ? FolioTheme.warning : FolioTheme.secondaryText)
        let settled = bill.financedFen > 0 ? "已转分期" : (bill.paidFen < bill.amountFen ? "已结清" : "已还清")
        Text(bill.isPaid ? settled : overdue ? "已逾期" : bill.paidFen > 0 ? "部分已还" : "待还款")
            .font(FolioFont.caption.weight(.medium))
            .foregroundStyle(color)
    }
}

struct CreditGroup<Item: Identifiable, Row: View>: View {
    let title: String
    let items: [Item]
    let unit: String
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                FolioSectionHeader(title, subtitle: "\(items.count) \(unit)").padding(.horizontal, 4)
                FolioCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            if item.id != items.first?.id { FolioDivider() }
                            row(item)
                        }
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

struct CreditItemRow: View {
    let item: CreditItem
    let hidden: Bool
    let entry: LedgerEntry?
    let present: (LedgerSheet) -> Void

    var body: some View {
        if let entry {
            EntryRow(entry: entry, hidden: hidden, showTime: true) { present(.detail(entry)) }
        } else {
            FolioLedgerLine(symbol: "clock.arrow.circlepath", tint: FolioTheme.secondaryText) {
                Text(item.isOpening ? "期初欠款" : item.memo ?? "消费").font(FolioFont.headline)
                Text(item.businessDay).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(hidden ? "••••••" : Yuan.format(item.amountFen)).font(FolioFont.amount)
            }
        }
    }
}
