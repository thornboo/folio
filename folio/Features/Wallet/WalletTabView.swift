import SwiftUI

struct WalletTabView: View {
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var showingCalculation = false
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                VStack(alignment: .leading, spacing: FolioLayout.cardInset) {
                    header
                    overview
                    if !snapshot.isEmpty { reconciliation }
                }
                accountSection(
                    "现金与储蓄", accounts: snapshot.accounts, kind: .bank,
                    emptyTitle: "添加现金或银行卡", emptyNote: "填入当前余额，就能计算可用现金和净资金。"
                ) { account in
                    cashRow(account)
                }
                accountSection(
                    "花呗与信用卡", accounts: snapshot.creditAccounts, kind: .payLater,
                    emptyTitle: "添加花呗或信用卡", emptyNote: "跟踪未出账消费、应还金额和还款日。"
                ) { card in
                    creditRow(card)
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
        .alert("净资金怎么算", isPresented: $showingCalculation) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(
                "净资金 = 可用现金 + 待退押金 + 信用账户溢缴款 + 借出未收本金 − 信用欠款 − 借款未还本金。"
                    + "信用欠款已含信用分期本金。可用现金扣除了冻结款，包含储蓄和心愿预留。"
                    + "借出款和押金收回后才可使用，溢缴款只抵扣同一信用账户的消费。")
        }
    }

    private var header: some View {
        FolioPageHeader("资产") {
            HStack(spacing: 8) {
                Button {
                    hidden.toggle()
                } label: {
                    toolIcon(hidden ? "eye.slash" : "eye")
                }
                .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
                .accessibilityIdentifier("wallet.mask")

                Button {
                    push(.settings)
                } label: {
                    toolIcon("gearshape")
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("wallet.settings")
            }
            .buttonStyle(.plain)
        }
    }

    private var reconciliation: some View {
        let count = snapshot.balanceChecks.count { $0.needsReview }
        return FolioCard(padding: 0) {
            VStack(spacing: 0) {
                Button {
                    push(.balances)
                } label: {
                    FolioLedgerLine(symbol: "checkmark.circle", tint: FolioTheme.accent, disclosure: true) {
                        Text("余额核对").font(FolioFont.headline)
                        Text("查找差额 · 查看调整记录").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    } value: {
                        if !hidden && count > 0 {
                            Text("\(count) 个待核对").font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wallet.balance")
                FolioDivider()
                FundCenterLink(snapshot: snapshot, hidden: hidden)
                FolioDivider()
                FinancingCenterLink(snapshot: snapshot, hidden: hidden)
            }
            .padding(.horizontal, FolioLayout.cardInset)
            .padding(.vertical, 4)
        }
    }

    private func toolIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(FolioTheme.text)
            .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
            .background(FolioTheme.card, in: Circle())
            .contentShape(Circle())
    }

    private func explainNetFunds() {
        showingCalculation = true
    }

    private var overview: some View {
        let net = snapshot.netFundsFen
        let noCash = snapshot.accounts.isEmpty
        return FolioPlanSummary(
            title: "净资金", amount: shown(net, missing: noCash ? "待添加现金账户" : "待核对"),
            amountID: "wallet.net", tint: !hidden && (net ?? 0) < 0 ? FolioTheme.warning : FolioTheme.text,
            titleID: "wallet.breakdown", details: explainNetFunds
        ) {
            FolioAmountPair(
                leftTitle: "可用现金", leftValue: shown(snapshot.cashFen, missing: noCash ? "未添加" : "待核对"),
                leftID: "wallet.cash", rightTitle: "信用欠款",
                rightValue: shown(snapshot.creditDebtFen), rightID: "wallet.debt")
            if !hidden, let credit = snapshot.cardCreditFen, credit > 0 {
                PlanValueLine("信用账户溢缴款", amount: Yuan.format(credit))
            }
            if !hidden, let deposit = snapshot.paidDepositFen, deposit > 0 {
                PlanValueLine("待退押金", amount: Yuan.format(deposit))
                    .accessibilityIdentifier("wallet.deposit")
            }
            if !hidden, let loans = snapshot.loanDebtFen, loans > 0 {
                PlanValueLine("借款未还本金", amount: Yuan.format(loans))
                    .accessibilityIdentifier("wallet.loanDebt")
            }
            if !hidden, let receivable = snapshot.receivableFen, receivable > 0 {
                PlanValueLine("借出未收本金", amount: Yuan.format(receivable))
                    .accessibilityIdentifier("wallet.receivable")
            }
            if !hidden, let unpaid = snapshot.outstandingClaimsFen, unpaid > 0 {
                NavigationLink(value: LedgerDestination.expenses) {
                    PlanValueLine("代付与报销待收", amount: Yuan.format(unpaid))
                }
                .accessibilityIdentifier("wallet.recoveries")
            }
            if !hidden, let payment = nextPayment {
                FolioDivider(inset: 0)
                upcoming(payment)
            }
        }
    }

    private func shown(_ amount: Int64?, missing: String = "待核对") -> String {
        hidden ? "••••••" : amount.map(Yuan.format) ?? missing
    }

    private var nextPayment: CreditDue? {
        let credit = snapshot.nextCreditPayment
        let contracts = snapshot.plan.payments.filter { $0.planID != nil }
        guard let financing = contracts.min(by: { ($0.dueOn, $0.id) < ($1.dueOn, $1.id) })
        else { return credit }
        if let credit, credit.dueOn <= financing.dueOn { return credit }
        return financing
    }

    private func upcoming(_ payment: CreditDue) -> some View {
        let late = payment.dueOn < snapshot.plan.window.today
        let title = payment.estimated ? "预计还款" : (late ? "逾期待还" : "下一笔还款")
        let tint = late ? FolioTheme.warning : FolioTheme.accent
        return Button {
            if let id = payment.planID {
                push(.financingPlan(id))
            } else if let statementID = payment.statementID {
                push(.statement(payment.creditID, statementID))
            } else {
                push(.credit(payment.creditID))
            }
        } label: {
            FolioLedgerLine(symbol: late ? "exclamationmark.circle" : "calendar", tint: tint, disclosure: true) {
                Text(title).font(FolioFont.headline).foregroundStyle(late ? FolioTheme.warning : FolioTheme.text)
                Text("\(payment.name) · \(timing(payment.dueOn, estimated: payment.estimated))")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(Yuan.format(payment.amountFen))
                    .font(FolioFont.amount).foregroundStyle(tint)
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, -6)
        .accessibilityHint(payment.planID != nil ? "查看合同和还款记录" : (payment.estimated ? "查看未出账消费" : "查看本期账单和还款记录"))
        .accessibilityIdentifier("wallet.nextPayment")
    }

    private func timing(_ day: String, estimated: Bool) -> String {
        let today = snapshot.plan.window.today
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = CreditCycle.date(today, timeZone: .gmt),
            let end = CreditCycle.date(day, timeZone: .gmt),
            let days = calendar.dateComponents([.day], from: start, to: end).day
        else { return day }
        let date = calendar.dateComponents([.month, .day], from: end)
        guard let month = date.month, let number = date.day else { return day }
        let stamp = "\(month)月\(number)日"
        switch days {
        case ..<0: return estimated ? "\(stamp) · 待核对" : "\(stamp) · 已逾期 \(-days) 天"
        case 0: return "今天"
        case 1: return "明天 · \(stamp)"
        case 2...31: return "\(days) 天后 · \(stamp)"
        default: return day
        }
    }

    private func accountSection<Account: Identifiable, Row: View>(
        _ title: String, accounts: [Account], kind: AccountKind, emptyTitle: String, emptyNote: String,
        @ViewBuilder row: @escaping (Account) -> Row
    ) -> some View {
        let addID = kind.isCredit ? "home.addCredit" : "home.addAccount"
        return VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader(title, subtitle: accounts.isEmpty ? nil : "\(accounts.count) 个账户") {
                if !accounts.isEmpty {
                    Button {
                        present(.account(kind))
                    } label: {
                        Label("添加", systemImage: "plus")
                            .font(FolioFont.detail.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .frame(minHeight: FolioLayout.minHit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -8)
                    .accessibilityLabel(emptyTitle)
                    .accessibilityIdentifier(addID)
                }
            }
            .padding(.horizontal, 4)
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    if accounts.isEmpty {
                        Button {
                            present(.account(kind))
                        } label: {
                            FolioLedgerLine(symbol: "plus", tint: FolioTheme.accent) {
                                Text(emptyTitle).font(FolioFont.headline).foregroundStyle(FolioTheme.accent)
                                Text(emptyNote).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                            } value: {
                                EmptyView()
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(addID)
                    } else {
                        ForEach(accounts) { account in
                            if account.id != accounts.first?.id { FolioDivider() }
                            row(account)
                        }
                    }
                }
                .padding(.horizontal, FolioLayout.cardInset)
                .padding(.vertical, 4)
            }
        }
    }

    private func cashRow(_ account: LedgerAccount) -> some View {
        let reserved = snapshot.savings.reservedFen(in: account.id)
        let style = FolioCategoryStyle.forAccount(account.kind)
        return Button {
            push(.history(.account(account.id)))
        } label: {
            FolioLedgerLine(symbol: style.symbol, tint: style.color, disclosure: true) {
                Text(account.name).font(FolioFont.headline)
                Group {
                    if !hidden && reserved > 0 {
                        if reserved > account.availableToPayFen {
                            Text("储蓄预留缺口 \(Yuan.format(reserved - account.availableToPayFen))")
                                .foregroundStyle(FolioTheme.warning)
                        } else {
                            Text("储蓄预留 \(Yuan.format(reserved))")
                        }
                    }
                    if !hidden && account.heldFen > 0 {
                        Text("冻结 \(Yuan.format(account.heldFen))")
                    }
                    if hidden || (reserved == 0 && account.heldFen == 0) {
                        Text(account.kind.title)
                    }
                }
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                .monospacedDigit().privacySensitive()
            } value: {
                FolioLedgerAmount(hidden ? "••••••" : Yuan.format(account.balanceFen)).font(FolioFont.amount)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.\(account.name)")
    }

    private func creditRow(_ card: CreditAccount) -> some View {
        let style = FolioCategoryStyle.forAccount(card.kind)
        let today = snapshot.plan.window.today
        return Button {
            push(.credit(card.id))
        } label: {
            FolioLedgerLine(symbol: style.symbol, tint: style.color, disclosure: true) {
                Text(card.name).font(FolioFont.headline)
                Group {
                    if hidden {
                        Text(card.kind.title)
                    } else if let bill = card.nextUnpaid {
                        let overdue = bill.isOverdue(on: today)
                        let due = overdue ? "\(bill.dueOn) 已逾期" : "\(bill.dueOn) 还款"
                        Text(
                            bill.remainingFen == card.outstandingFen
                                ? due : "本期应还 \(Yuan.format(bill.remainingFen)) · \(due)"
                        )
                        .foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
                        if card.unbilledFen > 0 {
                            Text("未出账 \(Yuan.format(card.unbilledFen))")
                        }
                    } else if card.installmentFen > 0 {
                        Text("分期本金 \(Yuan.format(card.installmentFen))")
                    } else if card.heldFen > 0 {
                        Text("冻结及待结算 \(Yuan.format(card.heldFen))")
                    } else if card.creditBalanceFen > 0 {
                        Text("溢缴款 \(Yuan.format(card.creditBalanceFen))")
                    } else if card.unbilledFen > 0 {
                        Text("未出账 · 每月 \(card.paymentDay) 日还款")
                    } else {
                        Text("已结清")
                    }
                }
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                .monospacedDigit().privacySensitive()
            } value: {
                FolioLedgerAmount(hidden ? "••••••" : Yuan.format(card.outstandingFen)).font(FolioFont.amount)
                Text("总欠款").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("credit.\(card.name)")
    }
}
