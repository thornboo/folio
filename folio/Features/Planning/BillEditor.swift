import SwiftUI

extension PlannedBill {
    var repeatCaption: String? {
        if recurrence == .once { return nil }
        if recurrence == .monthly, let monthlyDay { return "每月 \(monthlyDay) 日" }
        return recurrence.title
    }
}

struct BillEditor: View {
    let accounts: [LedgerAccount]
    @State private var name = ""
    @State private var amount = ""
    @State private var due = Date()
    @State private var repeats = false
    @State private var frequency: PlanRecurrence = .monthly
    @State private var anchor: Int?
    @State private var accountID = ""
    @State private var request = UUID()

    private var recurrence: PlanRecurrence { repeats ? frequency : .once }
    private var calendar: Calendar { Calendar(identifier: .gregorian) }
    private var day: Int { calendar.component(.day, from: due) }
    private var monthlyDay: Int? {
        switch recurrence {
        case .once, .weekly: nil
        case .monthly, .quarterly, .yearly: anchor ?? day
        }
    }

    private var firstPayment: Binding<Date> {
        Binding(
            get: { due },
            set: { value in
                due = value
                anchor = nil
            })
    }

    // A February first payment may still be due on the 31st in longer months.
    private var repeatDay: Binding<Int> {
        Binding(
            get: { anchor ?? day },
            set: { value in
                guard let end = calendar.range(of: .day, in: .month, for: due)?.last,
                    let date = calendar.date(byAdding: .day, value: min(value, end) - day, to: due)
                else { return }
                due = date
                anchor = value
            })
    }

    private var valid: Bool { cleaned(name) != nil && (Yuan.parse(amount) ?? 0) > 0 }

    var body: some View {
        LedgerForm(title: "添加待付", canSave: valid) {
            Section {
                TextField("名称，例如房租、宽带、会员", text: $name)
                    .accessibilityLabel("待付名称").accessibilityIdentifier("bill.name")
                AmountInput(text: $amount, id: "bill.amount").privacySensitive()
            } header: {
                Text("待付名称与金额")
            } footer: {
                Text("花呗和信用卡还款会自动带入，无需在这里重复添加。")
            }
            Section {
                DatePicker(repeats ? "首次付款日" : "付款日", selection: firstPayment, displayedComponents: .date)
                    .accessibilityIdentifier("bill.due")
                Toggle("重复付款", isOn: $repeats).accessibilityIdentifier("bill.monthly")
                if repeats {
                    Picker("重复周期", selection: $frequency) {
                        ForEach(PlanRecurrence.allCases.filter { $0 != .once }, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    .accessibilityIdentifier("bill.recurrence")
                    if monthlyDay != nil {
                        Picker("每期付款日", selection: repeatDay) {
                            ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                        }
                        .accessibilityIdentifier("bill.repeatDay")
                    }
                }
                if !accounts.isEmpty {
                    Picker("预计扣款账户", selection: $accountID) {
                        Text("暂不指定").tag("")
                        ForEach(accounts) { account in Text(account.name).tag(account.id) }
                    }.accessibilityIdentifier("bill.account")
                }
            } footer: {
                if let monthlyDay, monthlyDay > 28 {
                    Text("当月没有 \(monthlyDay) 日时取月底，之后仍按 \(monthlyDay) 日安排。")
                }
                Text("到期不会自动扣款。付款后可关联已有支出或登记新支出。")
            }
        } save: { store in
            guard let value = Yuan.parse(amount), valid else { throw PlanningError.invalidBill }
            try await store.addBill(
                name: name, amountFen: value, dueOn: BusinessDay.local(due),
                accountID: accountID.isEmpty ? nil : accountID, monthlyDay: monthlyDay, recurrence: recurrence,
                requestID: request)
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
        if payer?.includesInOpening(paidAt) == true || card?.includesInOpening(paidAt) == true {
            return "付款时间已在开账范围内，请核对期初金额。"
        }
        if let payer, payer.availableToPayFen < bill.amountFen {
            return PlanningError.insufficientBalance.errorDescription
        }
        if let limit = card?.purchaseCapacityFen, bill.amountFen > limit {
            return CreditError.overLimit.errorDescription
        }
        return nil
    }

    var body: some View {
        LedgerForm(
            title: "处理待付", canSave: linking ? !entryID.isEmpty : (!paidFrom.isEmpty && problem == nil),
            saveTitle: linking ? "关联" : "登记付款"
        ) {
            Section {
                PlanValueLine(bill.name, amount: Yuan.format(bill.amountFen), emphasis: true)
                LabeledContent("计划付款日", value: bill.dueOn)
                if let caption = bill.repeatCaption { LabeledContent("重复", value: caption) }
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
                        Text("只调整计划，不影响已记录的账单和余额。")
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
            Picker("付款账户", selection: $paidFrom) {
                Text("请选择").tag("")
                ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
                ForEach(snapshot.creditAccounts) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("bill.payer")
            if let payer { LabeledContent("可用余额", value: Yuan.format(payer.availableToPayFen)) }
            if let limit = card?.availableFen { LabeledContent("可用额度", value: Yuan.format(limit)) }
            DatePicker("付款时间", selection: $paidAt, in: ...Date())
            if let problem { Text(problem).font(.footnote).foregroundStyle(FolioTheme.danger) }
        }
    }

    private var existing: some View {
        Section {
            ForEach(matches) { entry in
                Button {
                    entryID = entry.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.memo ?? entry.category ?? entry.accountName).fontWeight(.medium)
                            Text("\(entry.businessDay) · \(entry.subtitle)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: entryID == entry.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(entryID == entry.id ? FolioTheme.accent : .secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("bill.match")
                    .accessibilityAddTraits(entryID == entry.id ? .isSelected : [])
            }
        } header: {
            Text("选择已记过的同额支出")
        } footer: {
            Text("关联后不会重复记账。")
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
