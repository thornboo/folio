import SwiftUI

struct BillEditor: View {
    let accounts: [LedgerAccount]
    @State private var name = ""
    @State private var amount = ""
    @State private var due = Date()
    @State private var repeats = false
    @State private var accountID = ""
    @State private var request = UUID()

    private var day: Int { Calendar(identifier: .gregorian).component(.day, from: due) }
    private var valid: Bool { cleaned(name) != nil && (Yuan.parse(amount) ?? 0) > 0 }

    var body: some View {
        LedgerForm(title: "添加待付", canSave: valid) {
            Section {
                TextField("名称，例如房租或宽带", text: $name).accessibilityIdentifier("bill.name")
                AmountInput(text: $amount, id: "bill.amount")
            } footer: {
                Text("填写还没支付的固定支出。花呗和信用卡还款已从信用账户带入，无需重复添加。")
            }
            Section {
                DatePicker(repeats ? "首次付款日" : "付款日", selection: $due, displayedComponents: .date)
                    .accessibilityIdentifier("bill.due")
                Toggle("每月重复", isOn: $repeats).accessibilityIdentifier("bill.monthly")
                if !accounts.isEmpty {
                    Picker("预计扣款账户", selection: $accountID) {
                        Text("暂不指定").tag("")
                        ForEach(accounts) { account in Text(account.name).tag(account.id) }
                    }.accessibilityIdentifier("bill.account")
                }
            } footer: {
                if repeats {
                    Text("每月 \(day) 日，短月取当月最后一天。已过期但未结清的款项也会计入待付。")
                } else {
                    Text("到期不会自动扣款。实际支付后可登记，或关联已有支出。")
                }
            }
        } save: { store in
            guard let value = Yuan.parse(amount), valid else { throw PlanningError.invalidBill }
            try await store.addBill(
                name: name, amountFen: value, dueOn: BusinessDay.local(due),
                accountID: accountID.isEmpty ? nil : accountID, monthlyDay: repeats ? day : nil, requestID: request)
        }
    }
}

struct BillSettlement: View {
    let bill: PlannedBill
    let snapshot: LedgerSnapshot
    let matches: [LedgerEntry]
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @State private var paidFrom: String
    @State private var linking: Bool
    @State private var entryID = ""
    @State private var paidAt = Date()
    @State private var request = UUID()
    @State private var cancelling = false
    @State private var issue: String?

    init(bill: PlannedBill, snapshot: LedgerSnapshot) {
        self.bill = bill
        self.snapshot = snapshot
        matches = snapshot.entries.filter {
            $0.kind == .expense && $0.amountFen == bill.amountFen && !$0.isReversed && $0.linkedBill == nil
                && $0.linkedWish == nil
        }
        _linking = State(initialValue: !matches.isEmpty)
        let preferred = snapshot.accounts.first { $0.id == bill.accountID }
        _paidFrom = State(initialValue: preferred?.id ?? (snapshot.accounts.count == 1 ? snapshot.accounts[0].id : ""))
    }

    private var payer: LedgerAccount? { snapshot.accounts.first { $0.id == paidFrom } }
    private var card: CreditAccount? { snapshot.creditAccounts.first { $0.id == paidFrom } }
    private var problem: String? {
        if let opening = payer?.openingDay ?? card?.openingDay, BusinessDay.local(paidAt) < opening {
            return "付款时间不能早于开账日期。"
        }
        if let payer, payer.availableToPayFen < bill.amountFen {
            return PlanningError.insufficientBalance.errorDescription
        }
        if let limit = card?.availableFen, bill.amountFen > limit { return CreditError.overLimit.errorDescription }
        return nil
    }

    var body: some View {
        LedgerForm(
            title: "待付详情", canSave: linking ? !entryID.isEmpty : (!paidFrom.isEmpty && problem == nil),
            saveTitle: linking ? "关联" : "登记"
        ) {
            Section {
                LabeledContent(bill.name, value: Yuan.format(bill.amountFen)).font(.headline)
                LabeledContent("计划付款日", value: bill.dueOn)
                if let day = bill.monthlyDay { LabeledContent("重复", value: "每月 \(day) 日") }
            }
            if !matches.isEmpty {
                Picker("处理方式", selection: $linking) {
                    Text("关联已有支出").tag(true)
                    Text("登记新支出").tag(false)
                }.pickerStyle(.segmented)
            }
            if linking {
                existing
            } else {
                payment
            }
            Section {
                Button(bill.seriesID == nil ? "取消这笔待付" : "跳过或停止重复", role: .destructive) { cancelling = true }
                    .accessibilityIdentifier("bill.cancel")
                    .confirmationDialog("如何处理这笔待付？", isPresented: $cancelling, titleVisibility: .visible) {
                        Button(bill.seriesID == nil ? "确认取消待付" : "仅跳过这一次", role: .destructive) { cancel(stop: false) }
                        if bill.seriesID != nil {
                            Button("从本次起停止重复", role: .destructive) { cancel(stop: true) }
                        }
                        Button("返回", role: .cancel) {}
                    } message: {
                        Text("只调整资金计划，已登记的交易和账户余额会保留。")
                    }
            }
        } save: { store in
            if linking {
                try await store.linkBill(bill, to: entryID, requestID: request)
            } else {
                try await store.payBill(bill, from: paidFrom, requestID: request, date: paidAt)
            }
        }
        .alert("未能更新待付", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var payment: some View {
        Section {
            Picker("实际付款账户", selection: $paidFrom) {
                Text("请选择").tag("")
                ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
                ForEach(snapshot.creditAccounts) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("bill.payer")
            if let payer { LabeledContent("可用余额", value: Yuan.format(payer.availableToPayFen)) }
            if let limit = card?.availableFen { LabeledContent("可用额度", value: Yuan.format(limit)) }
            DatePicker("付款时间", selection: $paidAt, in: ...Date())
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        } footer: {
            Text("请在实际付款后登记。只在本地新增一笔支出，不会发起扣款。")
        }
    }

    private var existing: some View {
        Section {
            ForEach(matches) { entry in
                Button {
                    entryID = entry.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.memo ?? entry.category ?? entry.accountName)
                            Text("\(entry.businessDay) · \(entry.subtitle)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: entryID == entry.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(entryID == entry.id ? Color.blue : .secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("bill.match")
                    .accessibilityAddTraits(entryID == entry.id ? .isSelected : [])
            }
        } header: {
            Text("选择同额支出")
        } footer: {
            Text("请核对日期和账户。关联后不会再次记账，可在账单详情解除关联。")
        }
    }

    private func cancel(stop: Bool) {
        Task {
            do {
                try await session.save { store in
                    try await store.cancelBill(bill, stopRepeating: stop, requestID: request)
                }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
