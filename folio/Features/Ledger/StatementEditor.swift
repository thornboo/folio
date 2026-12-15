import SwiftUI

struct StatementEditor: View {
    let card: CreditAccount
    let entries: [String: LedgerEntry]
    @State private var closesOn: Date
    @State private var dueOn: Date
    @State private var excluded = Set<String>()
    @State private var reported = ""
    @State private var request = UUID()

    init(card: CreditAccount, entries: [LedgerEntry]) {
        self.card = card
        self.entries = Dictionary(
            uniqueKeysWithValues: entries.filter {
                $0.draft.accountID == card.id && $0.kind == .expense && !$0.isReversed && $0.statementID == nil
            }.map { ($0.id, $0) })
        let today = BusinessDay.local(Date())
        let close = min(today, card.suggestedClosingDay ?? today)
        let due = CreditCycle.dueDay(for: close, paymentDay: card.paymentDay) ?? close
        _closesOn = State(initialValue: CreditCycle.date(close) ?? Date())
        _dueOn = State(initialValue: CreditCycle.date(due) ?? Date())
    }

    private var eligible: [CreditItem] {
        let date = BusinessDay.local(closesOn)
        return card.unbilled.filter { $0.businessDay <= date }
    }
    private var selected: [CreditItem] { eligible.filter { !excluded.contains($0.id) } }
    private var total: Int64 { selected.reduce(0) { $0 + $1.amountFen } }
    private var matched: Bool { reported.isEmpty || Yuan.parse(reported) == total }
    private var validDate: Bool { BusinessDay.local(closesOn) > (card.statements.first?.closesOn ?? "") }

    var body: some View {
        LedgerForm(title: "核对账单", canSave: validDate && total > 0 && matched, saveTitle: "确认") {
            Section {
                LabeledContent("账户", value: card.name)
                DatePicker("出账日期", selection: $closesOn, in: ...Date(), displayedComponents: .date)
                    .accessibilityIdentifier("statement.closeDate")
                    .onChange(of: closesOn) {
                        let close = BusinessDay.local(closesOn)
                        if let day = CreditCycle.dueDay(for: close, paymentDay: card.paymentDay),
                            let date = CreditCycle.date(day)
                        {
                            dueOn = date
                        }
                    }
                DatePicker("还款日期", selection: $dueOn, in: closesOn..., displayedComponents: .date)
                    .accessibilityIdentifier("statement.dueDate")
            } footer: {
                if !validDate {
                    Text("出账日期必须晚于上一期。").foregroundStyle(.red)
                } else {
                    Text("请按平台已出具的账单确认日期。出账不会扣减现金，也不增加消费。")
                }
            }
            Section {
                HStack {
                    Text("本期合计").fontWeight(.medium)
                    Spacer()
                    Text(Yuan.format(total)).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        .accessibilityIdentifier("statement.sum")
                }
                HStack {
                    Text("实际金额")
                    TextField("可填入金额核对", text: $reported).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                        .accessibilityIdentifier("statement.reported")
                }
            } footer: {
                if !matched {
                    Text("金额与所选明细不一致，请核对账单后再确认。").foregroundStyle(.red)
                } else {
                    Text("留空将使用所选项目合计。取消勾选的消费会保留到后续账期。")
                }
            }
            Section("已选 \(selected.count) / \(eligible.count) 笔") {
                if eligible.isEmpty { Text("该日期前没有未出账的项目。").foregroundStyle(.secondary) }
                ForEach(eligible) { item in
                    let entry = entries[item.id]
                    let title = item.isOpening ? "期初欠款" : entry?.title ?? item.memo ?? "消费"
                    let note = [entry?.channel, entry?.localTimeLabel ?? item.businessDay]
                        .compactMap { $0 }.joined(separator: " · ")
                    Button {
                        if !excluded.insert(item.id).inserted { excluded.remove(item.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: excluded.contains(item.id) ? "circle" : "checkmark.circle.fill")
                                .font(.title3).foregroundStyle(excluded.contains(item.id) ? Color.secondary : .blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).lineLimit(1)
                                Text(note).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer()
                            Text(Yuan.format(item.amountFen)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(title)，\(note)，\(Yuan.format(item.amountFen))")
                        .accessibilityValue(excluded.contains(item.id) ? "未选" : "已选")
                        .accessibilityIdentifier("statement.item")
                }
            }
        } save: { store in
            try await store.closeStatement(
                accountID: card.id, closesOn: closesOn, dueOn: dueOn,
                reportedFen: reported.isEmpty ? total : Yuan.parse(reported), includedIDs: Set(selected.map(\.id)),
                requestID: request)
        }
    }
}

struct RepaymentEditor: View {
    let card: CreditAccount
    let bill: CreditStatement
    let accounts: [LedgerAccount]
    @State private var source: String
    @State private var value = ""
    @State private var date = Date()
    @State private var request = UUID()

    init(card: CreditAccount, bill: CreditStatement, accounts: [LedgerAccount]) {
        self.card = card
        self.bill = bill
        self.accounts = accounts
        let saved = accounts.first(where: { $0.id == card.payFromID })?.id
        _source = State(initialValue: saved ?? (accounts.count == 1 ? accounts[0].id : ""))
    }

    private var payer: LedgerAccount? { accounts.first { $0.id == source } }
    private var amount: Int64 { Yuan.parse(value) ?? 0 }
    private var valid: Bool {
        guard let payer else { return false }
        return amount > 0 && amount <= bill.remainingFen && amount <= payer.availableToPayFen
            && BusinessDay.local(date) >= max(bill.closesOn, payer.openingDay)
    }

    var body: some View {
        LedgerForm(title: "记录还款", canSave: valid) {
            Section {
                LabeledContent("信用账户", value: card.name)
                LabeledContent("出账日期", value: bill.closesOn)
                LabeledContent("剩余应还", value: Yuan.format(bill.remainingFen))
                AmountInput(text: $value, id: "payment.amount")
                Button("填入全部应还") { value = Yuan.input(bill.remainingFen) }
                    .accessibilityIdentifier("payment.full")
            } footer: {
                if amount > bill.remainingFen {
                    Text("金额超过本期剩余应还。").foregroundStyle(.red)
                } else if valid {
                    Text("登记后本期剩余应还 \(Yuan.format(bill.remainingFen - amount))")
                        .accessibilityIdentifier("payment.preview")
                }
            }
            Section {
                Picker("还款账户", selection: $source) {
                    Text("请选择").tag("")
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                }.accessibilityIdentifier("payment.payer")
                if let payer {
                    LabeledContent("账户余额", value: Yuan.format(payer.balanceFen))
                    if payer.heldFen > 0 {
                        LabeledContent("扣除冻结款后可还", value: Yuan.format(payer.availableToPayFen))
                    }
                    if amount > payer.availableToPayFen {
                        Text("还款账户余额不足。").font(.footnote).foregroundStyle(.red)
                    }
                }
                DatePicker("还款时间", selection: $date, in: ...Date()).accessibilityIdentifier("payment.date")
            } footer: {
                if BusinessDay.local(date) < max(bill.closesOn, payer?.openingDay ?? "") {
                    Text("还款时间不能早于出账日或账户开账日。").foregroundStyle(.red)
                } else {
                    Text("请在实际还款后登记。仅更新本地账本，不会发起扣款，也不重复计算支出。")
                }
            }
        } save: { store in
            try await store.repay(statementID: bill.id, from: source, amountFen: amount, requestID: request, date: date)
        }
    }
}
