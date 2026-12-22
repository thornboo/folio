import SwiftUI

struct FinancingDetail: View {
    private struct Undo {
        let id = UUID()
        let plan: FinancingPlan
    }

    let snapshot: LedgerSnapshot
    let planID: String
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var paying: FinancingPlan?
    @State private var confirmation: Undo?
    @State private var issue: String?

    var body: some View {
        if let plan = snapshot.financingPlans.first(where: { $0.id == planID }) {
            List {
                summary(plan)
                contract(plan)
                history(plan)
                let original = (try? plan.terms.schedule()) ?? []
                Section("期次明细") {
                    ForEach(plan.periods) { period in
                        let index = period.sequence - 1
                        FinancingPeriodRow(
                            period: period, original: original.indices.contains(index) ? original[index] : nil)
                    }
                }
            }
            .privacySensitive()
            .navigationTitle(plan.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $paying) { selected in
                AmountVisibilityGate { FinancingPaymentEditor(plan: selected, accounts: snapshot.accounts) }
            }
            .confirmationDialog(
                "确认撤销？", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                titleVisibility: .visible, presenting: confirmation
            ) { action in
                Button("确认撤销", role: .destructive) { undo(action) }
                Button("取消", role: .cancel) {}
            } message: { action in
                if action.plan.payments.first?.isWaiver == true {
                    Text("撤销本次息费减免，恢复原应还金额。现金余额不变。")
                } else if let payment = action.plan.payments.first {
                    Text("撤销 \(payment.businessDay) 的 \(Yuan.format(payment.amountFen))，恢复这笔收还款前的账户余额和还款计划。")
                } else {
                    Text(action.plan.kind.isCredit ? "分期将撤销，剩余本金恢复到原消费或账单。" : "合同将撤销，借款或转出本金会同步冲销。")
                }
            }
            .alert("无法撤销", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        } else {
            ContentUnavailableView("合同已撤销", systemImage: "doc")
        }
    }

    private func summary(_ plan: FinancingPlan) -> some View {
        let incoming = plan.kind.isReceivable
        return Section {
            LabeledContent(incoming || plan.kind == .borrow ? "对方" : "名称", value: plan.name)
            PlanValueLine(incoming ? "剩余应收" : "剩余应还", amount: Yuan.format(plan.remainingFen), emphasis: true)
                .accessibilityIdentifier("financing.remaining")
            PlanValueLine("剩余本金", amount: Yuan.format(plan.remainingPrincipalFen))
            PlanValueLine("剩余利息", amount: Yuan.format(plan.remainingInterestFen))
            PlanValueLine("剩余费用", amount: Yuan.format(plan.remainingFeeFen))
            if plan.isPaid {
                Label("已结清", systemImage: "checkmark.circle").foregroundStyle(FolioTheme.positive)
            } else {
                if let next = plan.nextPeriod {
                    let day = next.dueOn ?? "未约定日期"
                    let late = next.dueOn.map { $0 < snapshot.plan.window.today } ?? false
                    let label = "第 \(next.sequence) 期 · \(day)\(late ? " 已逾期" : "")"
                    PlanValueLine(label, amount: Yuan.format(next.remainingFen))
                        .foregroundStyle(late ? FolioTheme.warning : FolioTheme.text)
                }
                Button(incoming ? "登记收款" : "登记还款") { paying = plan }
                    .disabled(session.saving)
                    .accessibilityIdentifier("financing.pay")
            }
        }
    }

    private func contract(_ plan: FinancingPlan) -> some View {
        Section("合同约定") {
            LabeledContent("开始日期", value: plan.businessDay)
            if let card = snapshot.creditAccounts.first(where: { $0.id == plan.accountID }) {
                LabeledContent("信用账户", value: card.name)
                if let bill = card.statements.first(where: { $0.id == plan.sourceID }) {
                    NavigationLink("\(bill.closesOn) 原账单", value: LedgerDestination.statement(card.id, bill.id))
                } else if let original = snapshot.entries.first(where: { $0.id == plan.sourceID }) {
                    LabeledContent("原消费", value: "\(original.title) · \(original.businessDay)")
                }
            }
            LabeledContent(plan.kind.isReceivable ? "默认收款账户" : "默认还款账户", value: cashName(plan.cashAccountID))
            PlanValueLine("合同本金 · \(plan.terms.count) 期", amount: Yuan.format(plan.terms.principalFen))
            PlanValueLine("总利息", amount: Yuan.format(plan.terms.interestFen))
            PlanValueLine("总费用", amount: Yuan.format(plan.terms.feeFen))
            if !plan.kind.isReceivable {
                let reserve = plan.terms.firstDueOn == nil ? "全部剩余本息费用" : reserveName(plan.terms.policy)
                LabeledContent("还款预留", value: reserve)
            }
        }
    }

    private func reserveName(_ policy: SpendingPlan.ReservePolicy) -> String {
        switch policy {
        case .currentPeriod: "本期应还"
        case .nextPeriods(let count): "最近 \(count) 期"
        case .fullPrincipal: "全部剩余本金"
        }
    }

    private func cashName(_ id: String) -> String {
        snapshot.accounts.first { $0.id == id }?.name ?? "原账户"
    }

    private func history(_ plan: FinancingPlan) -> some View {
        let incoming = plan.kind.isReceivable
        return Section {
            ForEach(plan.payments) { payment in
                if payment.isWaiver {
                    LabeledContent(payment.businessDay, value: "剩余息费减免结清")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        let label = "\(payment.businessDay) · \(cashName(payment.cashAccountID))"
                        PlanValueLine(label, amount: Yuan.format(payment.amountFen))
                        FinancingBreakdown(
                            principal: payment.principalFen, interest: payment.interestFen, fee: payment.feeFen)
                    }
                }
            }
            Button(role: .destructive) {
                confirmation = Undo(plan: plan)
            } label: {
                if plan.payments.first?.isWaiver == true {
                    Text("撤销息费减免")
                } else {
                    Text(plan.payments.isEmpty ? "撤销合同" : (incoming ? "撤销最近一笔收款" : "撤销最近一笔还款"))
                }
            }
            .accessibilityIdentifier(plan.payments.isEmpty ? "financing.cancel" : "financing.reverse")
            .disabled(session.saving)
        } header: {
            Text(incoming ? "收款记录" : "还款记录")
        } footer: {
            if !plan.payments.isEmpty {
                Text("从最近一笔开始撤销。所有款项撤销后可撤销合同。")
            }
        }
    }

    private func undo(_ action: Undo) {
        Task {
            do {
                try await session.save { store in
                    guard case .ready(let current) = session.state, current.financingPlans.contains(action.plan)
                    else { throw FinancingError.planChanged }
                    if let payment = action.plan.payments.first {
                        _ = try await store.reverseFinancingPayment(payment, requestID: action.id)
                    } else {
                        _ = try await store.cancelFinancing(planID: planID, requestID: action.id)
                    }
                }
                if action.plan.payments.isEmpty { dismiss() }
            } catch { issue = messageForLedgerError(error) }
        }
    }
}

struct FinancingPeriodRow: View {
    let period: FinancingPeriod
    var original: FinancingPeriod?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine(
                "第 \(period.sequence) 期 · \(period.dueOn ?? "未约定日期")",
                amount: period.remainingFen == 0 ? "已结清" : Yuan.format(period.remainingFen))
            if period.remainingFen > 0 {
                FinancingBreakdown(principal: period.principalFen, interest: period.interestFen, fee: period.feeFen)
            }
            if let original, original.remainingFen != period.remainingFen {
                Text("原定 \(Yuan.format(original.remainingFen))")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
        }
    }
}

private struct FinancingBreakdown: View {
    let principal: Int64
    let interest: Int64
    let fee: Int64

    var body: some View {
        Text("本金 \(Yuan.format(principal)) · 利息 \(Yuan.format(interest)) · 费用 \(Yuan.format(fee))")
            .font(FolioFont.caption).monospacedDigit().foregroundStyle(FolioTheme.secondaryText)
    }
}

private struct FinancingPaymentEditor: View {
    private enum Method: Hashable { case scheduled, principal, payoff }

    let plan: FinancingPlan
    let accounts: [LedgerAccount]
    @Environment(LedgerSession.self) private var session
    @State private var accountID: String
    @State private var method = Method.scheduled
    @State private var amount: String
    @State private var interest: String
    @State private var fee: String
    @State private var date = Date()
    @State private var request = UUID()

    init(plan: FinancingPlan, accounts: [LedgerAccount]) {
        self.plan = plan
        self.accounts = accounts
        _accountID = State(initialValue: plan.cashAccountID)
        _amount = State(initialValue: Yuan.input(plan.nextPeriod?.remainingFen ?? plan.remainingFen))
        _interest = State(initialValue: Yuan.input(plan.remainingInterestFen))
        _fee = State(initialValue: Yuan.input(plan.remainingFeeFen))
    }

    private var incoming: Bool { plan.kind.isReceivable }

    private var payment: (amount: Int64, mode: FinancingPaymentMode)? {
        switch method {
        case .scheduled:
            guard let value = Yuan.parse(amount), value > 0, value <= plan.remainingFen else { return nil }
            return (value, .scheduled)
        case .principal:
            guard let value = Yuan.parse(amount), value > 0, value <= plan.remainingPrincipalFen,
                value < plan.remainingPrincipalFen || value == plan.remainingFen
            else { return nil }
            return (value, .principalOnly)
        case .payoff:
            guard let interest = Yuan.parse(interest), let fee = Yuan.parse(fee),
                let total = try? sumFen(plan.remainingPrincipalFen, interest, fee), total > 0 || plan.kind.isCredit
            else { return nil }
            return (total, .payoff(interestFen: interest, feeFen: fee))
        }
    }

    var body: some View {
        let payment = self.payment
        let earliest = plan.payments.first?.businessDay ?? plan.businessDay
        let outOfOrder = BusinessDay.local(date) < earliest
        LedgerForm(
            title: incoming ? "登记收款" : "登记还款", canSave: payment != nil && !outOfOrder,
            saveTitle: method == .payoff ? "确认结清" : "确认"
        ) {
            Section {
                LabeledContent(plan.kind.title, value: plan.name)
                PlanValueLine(incoming ? "剩余应收" : "剩余应还", amount: Yuan.format(plan.remainingFen))
                Picker("方式", selection: $method) {
                    Text(incoming ? "按期收款" : "按期还款").tag(Method.scheduled)
                    if plan.remainingPrincipalFen > 0 {
                        Text(incoming ? "提前收本金" : "提前还本金").tag(Method.principal)
                    }
                    Text("结清").tag(Method.payoff)
                }
                .accessibilityIdentifier("financing.method")
            }
            Section {
                if method == .payoff {
                    PlanValueLine("全部剩余本金", amount: Yuan.format(plan.remainingPrincipalFen))
                    FinancingAmountField(title: "实际剩余利息", value: $interest, id: "financing.payoffInterest")
                    FinancingAmountField(title: "实际剩余费用", value: $fee, id: "financing.payoffFee")
                    if let payment {
                        PlanValueLine("本次结清合计", amount: Yuan.format(payment.amount), emphasis: true)
                            .accessibilityIdentifier("financing.payoffTotal")
                    }
                } else {
                    if method == .principal {
                        PlanValueLine("剩余本金", amount: Yuan.format(plan.remainingPrincipalFen))
                    } else if let next = plan.nextPeriod {
                        PlanValueLine("第 \(next.sequence) 期剩余", amount: Yuan.format(next.remainingFen))
                    }
                    AmountInput(text: $amount, id: "financing.paymentAmount")
                }
            } footer: {
                switch method {
                case .scheduled:
                    Text("可分次或跨期，按期依次抵扣利息、费用、本金。金额不能超过剩余应收或应还。")
                case .principal:
                    Text("只抵扣本金，利息和费用保持不变。还有利息或费用时，最后一笔本金请用「结清」处理。")
                case .payoff:
                    Text("按本次实际应收或应付填写，已减免的利息或费用填 0。确认后合同结清。")
                }
                if payment == nil && (method == .payoff || !amount.isEmpty) {
                    Text("请核对本次金额和剩余本息费用。").foregroundStyle(FolioTheme.danger)
                }
            }
            Section {
                if payment?.amount == 0 {
                    Text("仅登记剩余息费减免，不影响现金余额和消费统计。")
                } else {
                    Picker(incoming ? "收款账户" : "付款账户", selection: $accountID) {
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }.accessibilityIdentifier("financing.paymentAccount")
                }
                DatePicker("实际时间", selection: $date, in: ...Date()).accessibilityIdentifier("financing.paymentDate")
                if outOfOrder { Text("请按发生顺序登记，日期不能早于 \(earliest)。").foregroundStyle(FolioTheme.danger) }
            }
        } save: { store in
            guard let payment, case .ready(let current) = session.state, current.financingPlans.contains(plan)
            else { throw FinancingError.planChanged }
            _ = try await store.payFinancing(
                planID: plan.id, accountID: accountID, amountFen: payment.amount, mode: payment.mode,
                requestID: request, date: date)
        }
        .onChange(of: method) {
            amount = method == .scheduled ? Yuan.input(plan.nextPeriod?.remainingFen ?? plan.remainingFen) : ""
        }
        .privacySensitive()
    }
}
