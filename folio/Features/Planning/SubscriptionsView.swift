import SwiftUI

struct SubscriptionLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool

    var body: some View {
        NavigationLink(value: LedgerDestination.subscriptions) {
            FolioLedgerLine(symbol: "repeat.circle", tint: FolioTheme.accent, disclosure: true) {
                Text("订阅与续费").font(FolioFont.headline)
                Text("管理自动续费记录和到期提醒").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                if !hidden && snapshot.subscriptionDueCount > 0 {
                    Text("\(snapshot.subscriptionDueCount) 项待核对").font(FolioFont.detail).foregroundStyle(
                        FolioTheme.warning)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan.subscriptions")
    }
}

private struct SubscriptionSelection: Identifiable {
    let id = UUID()
    var item: Subscription?
    var candidate: SubscriptionCandidate?
    var bill: PlannedBill?
}

struct SubscriptionsView: View {
    @Environment(LedgerSession.self) private var session
    @State private var editing: SubscriptionSelection?
    @State private var settling: PlannedBill?

    var body: some View {
        if case .ready(let snapshot) = session.state {
            let candidates = snapshot.subscriptionCandidates
            let bills = snapshot.availableSubscriptionBills
            List {
                Section {
                    Button("新增订阅", systemImage: "plus") { editing = .init() }
                        .accessibilityIdentifier("subscription.add")
                } footer: {
                    Text("提醒仅在 folio 内显示。自动续费状态由你记录，实际扣款和退订请在商户处办理。")
                }
                ForEach(snapshot.activeSubscriptions) { item in
                    Section {
                        PlanValueLine(item.name, amount: Yuan.format(item.amountFen), emphasis: true)
                        LabeledContent("自动续费", value: item.autoRenew ? "已开启" : "已关闭")
                        if let day = item.reminderOn {
                            let due = day <= snapshot.plan.window.today
                            LabeledContent(due ? "已到提醒日" : "下次提醒", value: day)
                                .foregroundStyle(due ? FolioTheme.warning : FolioTheme.secondaryText)
                        }
                        if let bill = item.nextBill {
                            Button("核对 \(bill.dueOn) 待付 · \(bill.recurrence.title)") { settling = bill }
                        }
                        Button("管理续费与提醒") { editing = .init(item: item) }
                            .accessibilityIdentifier("subscription.item.\(item.name)")
                    }
                }
                if !bills.isEmpty {
                    Section("从已有待付跟踪") {
                        ForEach(bills) { bill in
                            Button {
                                editing = .init(bill: bill)
                            } label: {
                                PlanValueLine("\(bill.name) · \(bill.dueOn)", amount: Yuan.format(bill.amountFen))
                            }
                        }
                    }
                }
                if !candidates.isEmpty {
                    Section {
                        ForEach(candidates) { candidate in
                            Button {
                                editing = .init(candidate: candidate)
                            } label: {
                                PlanValueLine(
                                    "\(candidate.name) · \(candidate.recurrence.title)",
                                    amount: Yuan.format(candidate.amountFen))
                            }
                        }
                    } header: {
                        Text("可能的订阅")
                    } footer: {
                        Text("同一账户最近三次同额消费符合固定周期。确认跟踪后才会安排待付。")
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("订阅与续费")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editing) { selection in
                AmountVisibilityGate { SubscriptionEditor(selection: selection, accounts: snapshot.accounts) }
            }
            .sheet(item: $settling) { bill in
                AmountVisibilityGate { BillSettlement(bill: bill, snapshot: snapshot) }
            }
        }
    }
}

private struct SubscriptionEditor: View {
    let selection: SubscriptionSelection
    let accounts: [LedgerAccount]
    @State private var name: String
    @State private var amount: String
    @State private var due: Date
    @State private var recurrence: PlanRecurrence
    @State private var accountID: String
    @State private var renewal: Bool
    @State private var lead: Int
    @State private var stop = false
    @State private var stopBills = false
    @State private var revise = false
    @State private var request = UUID()

    init(selection: SubscriptionSelection, accounts: [LedgerAccount]) {
        self.selection = selection
        self.accounts = accounts
        let source = selection.candidate
        let next = selection.item?.nextBill
        _name = State(initialValue: next?.name ?? source?.name ?? "")
        _amount = State(initialValue: (next?.amountFen ?? source?.amountFen).map(Yuan.input) ?? "")
        _due = State(initialValue: (next?.dueOn ?? source?.dueOn).flatMap { CreditCycle.date($0) } ?? Date())
        _recurrence = State(initialValue: next?.recurrence ?? source?.recurrence ?? .monthly)
        _accountID = State(initialValue: next?.accountID ?? source?.accountID ?? "")
        _renewal = State(initialValue: selection.item?.autoRenew ?? false)
        _lead = State(initialValue: selection.item?.reminderDays ?? 3)
    }

    var body: some View {
        let modifying = revise && !stop
        let valid =
            (selection.item != nil && !modifying) || selection.bill != nil
            || (cleaned(name) != nil && (Yuan.parse(amount) ?? 0) > 0
                && (!modifying || BusinessDay.local(due) >= BusinessDay.local(Date())))
        LedgerForm(
            title: selection.item?.name ?? "跟踪订阅", canSave: valid,
            saveTitle: selection.item == nil ? "确认跟踪" : (stop ? "确认停止" : "保存")
        ) {
            if let bill = selection.item?.nextBill, !stop {
                Section {
                    PlanValueLine("\(bill.dueOn) · \(bill.recurrence.title)", amount: Yuan.format(bill.amountFen))
                    if bill.dueOn >= BusinessDay.local(Date()) {
                        Toggle("从下次起修改扣款安排", isOn: $revise)
                    } else {
                        Text("请先核对逾期待付，再修改后续扣款安排。").font(.footnote)
                    }
                }
            }
            if let bill = selection.bill {
                Section {
                    PlanValueLine(bill.name, amount: Yuan.format(bill.amountFen))
                    LabeledContent(bill.recurrence.title, value: bill.dueOn)
                } footer: {
                    Text("沿用这条待付，不重复预留资金。")
                }
            } else if selection.item == nil || modifying {
                Section {
                    if !modifying { TextField("订阅名称", text: $name).accessibilityIdentifier("subscription.name") }
                    AmountInput(text: $amount, id: "subscription.amount")
                    Picker("续费周期", selection: $recurrence) {
                        ForEach(PlanRecurrence.allCases.filter { $0 != .once }, id: \.self) { Text($0.title).tag($0) }
                    }
                    if modifying {
                        DatePicker(
                            "下次付款日", selection: $due, in: Calendar.current.startOfDay(for: Date())...,
                            displayedComponents: .date)
                    } else {
                        DatePicker("下次付款日", selection: $due, displayedComponents: .date)
                    }
                    if !accounts.isEmpty {
                        Picker("预计扣款账户", selection: $accountID) {
                            Text("暂不指定").tag("")
                            ForEach(accounts) { Text($0.name).tag($0.id) }
                        }
                    }
                } footer: {
                    Text(modifying ? "从下一笔起替换原待付，保留已付的历史账单。" : "已有相同的重复待付时沿用原计划，否则按所选日期创建。")
                }
            }
            if !stop {
                Section {
                    Toggle("商户已开启自动续费", isOn: $renewal).accessibilityIdentifier("subscription.renewal")
                    Stepper(lead == 0 ? "到期当天提醒" : "提前 \(lead) 天提醒", value: $lead, in: 0...30)
                } footer: {
                    Text("自动续费开关只记录商户状态，不会改变待付计划，也不会替你开通或取消商户服务。")
                }
            }
            if selection.item != nil {
                Section {
                    Toggle("停止跟踪", isOn: $stop)
                    if stop { Toggle("同时停止今天及以后的待付", isOn: $stopBills) }
                } footer: {
                    Text("只停止跟踪会保留周期待付。停止待付会保留过去的记录。两种操作都不会取消商户服务。")
                }
            }
        } save: { store in
            if let item = selection.item, !modifying {
                try await store.changeSubscription(
                    item, to: stop ? .stop(stopBills: stopBills) : .settings(autoRenew: renewal, reminderDays: lead),
                    requestID: request)
            } else {
                let bill = selection.bill
                let day = bill?.dueOn ?? BusinessDay.local(due)
                let source = selection.candidate
                let next = selection.item?.nextBill
                var anchor = source?.dueOn == day && source?.recurrence == recurrence ? source?.anchorDay : nil
                if next?.dueOn == day && next?.recurrence == recurrence && recurrence != .weekly {
                    anchor = next?.monthlyDay
                }
                guard let value = bill?.amountFen ?? Yuan.parse(amount) else { throw PlanningError.invalidAmount }
                try await store.trackSubscription(
                    name: bill?.name ?? name, amountFen: value, firstDueOn: day,
                    accountID: bill?.accountID ?? cleaned(accountID), recurrence: bill?.recurrence ?? recurrence,
                    anchorDay: anchor, existing: bill, replacing: selection.item, autoRenew: renewal,
                    reminderDays: lead, requestID: request)
            }
        }
        .privacySensitive()
    }
}
