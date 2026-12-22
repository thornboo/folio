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
        return (try? card.billable(on: date)) ?? []
    }
    private var selected: [CreditItem] { eligible.filter { !excluded.contains($0.id) } }
    private var total: Int64 { (try? selected.total(\.amountFen)) ?? 0 }
    private var matched: Bool { reported.isEmpty || Yuan.parse(reported) == total }
    private var validDate: Bool { BusinessDay.local(closesOn) > (card.statements.first?.closesOn ?? "") }

    var body: some View {
        LedgerForm(title: "核对账单", canSave: validDate && total > 0 && matched, saveTitle: "确认出账") {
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
                    Text("出账日期必须晚于上一期。").foregroundStyle(FolioTheme.danger)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本期合计").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    FolioLedgerAmount(Yuan.format(total))
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityIdentifier("statement.sum")
                }
                .padding(.vertical, 4)
                HStack {
                    Text("平台账单金额")
                    TextField("选填，用于核对", text: $reported)
                        .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                        .monospacedDigit().privacySensitive()
                        .accessibilityLabel("平台账单金额").accessibilityIdentifier("statement.reported")
                }
            } footer: {
                if !matched {
                    if let amount = Yuan.parse(reported) {
                        let difference = amount > total ? "少" : "多"
                        Text("已选明细比平台账单\(difference) \(Yuan.format(abs(amount - total)))，请核对下方消费。")
                            .foregroundStyle(FolioTheme.danger).monospacedDigit().privacySensitive()
                    } else {
                        Text("请输入有效金额，最多两位小数。").foregroundStyle(FolioTheme.danger)
                    }
                } else if selected.isEmpty && !eligible.isEmpty {
                    Text("至少选择一笔消费才能出账。").foregroundStyle(FolioTheme.warning)
                } else {
                    Text("出账只确认本期应还金额，未选项目留在未出账明细中。")
                }
            }
            Section("已选 \(selected.count) / \(eligible.count) 笔") {
                if eligible.isEmpty { Text("截至该日期没有未出账的项目。").foregroundStyle(FolioTheme.secondaryText) }
                ForEach(eligible) { item in
                    let entry = entries[item.id]
                    let title = item.isOpening ? "期初欠款" : entry?.title ?? item.memo ?? "消费"
                    let note = [entry?.channel, entry?.localTimeLabel ?? item.businessDay]
                        .compactMap { $0 }.joined(separator: " · ")
                    Button {
                        if !excluded.insert(item.id).inserted { excluded.remove(item.id) }
                    } label: {
                        let skipped = excluded.contains(item.id)
                        FolioLedgerLine(
                            symbol: skipped ? "circle" : "checkmark.circle.fill",
                            tint: skipped ? FolioTheme.secondaryText : FolioTheme.accent
                        ) {
                            Text(title).font(FolioFont.headline)
                            Text(note).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        } value: {
                            FolioLedgerAmount(Yuan.format(item.amountFen)).font(FolioFont.amount)
                        }
                    }
                    .buttonStyle(.plain)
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
    private var payable: Int64 { (try? card.payableFen(bill, at: date)) ?? 0 }
    private var valid: Bool {
        guard let payer else { return false }
        return amount > 0 && amount <= payable && amount <= payer.availableToPayFen
            && BusinessDay.local(date) >= bill.closesOn && !payer.includesInOpening(date)
            && !card.includesInOpening(date)
    }

    var body: some View {
        LedgerForm(title: "记一笔还款", canSave: valid) {
            Section {
                LabeledContent("信用账户", value: card.name)
                LabeledContent("出账日期", value: bill.closesOn)
                LabeledContent("还款日", value: bill.dueOn)
                PlanValueLine("剩余应还", amount: Yuan.format(payable), emphasis: true)
                if payable != bill.remainingFen {
                    Text("已按所选还款时间核对，之后的退款或欠款校准会另行抵扣。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } else if payable == 0 {
                    Text("请选择实际还款时间，核对抵扣前已还的金额。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
                AmountInput(text: $value, id: "payment.amount").privacySensitive()
                Button("填入全部应还") { value = Yuan.input(payable) }
                    .font(FolioFont.headline).foregroundStyle(FolioTheme.accent)
                    .accessibilityIdentifier("payment.full")
            } footer: {
                if amount > payable {
                    Text("金额超过本期剩余应还。").foregroundStyle(FolioTheme.danger)
                } else if valid {
                    Text("按所选时间，还款后剩余应还 \(Yuan.format(payable - amount))")
                        .font(FolioFont.detail).monospacedDigit().privacySensitive()
                        .foregroundStyle(FolioTheme.text)
                        .accessibilityIdentifier("payment.preview")
                } else if !value.isEmpty && Yuan.parse(value) == 0 {
                    Text("还款金额需大于零。").foregroundStyle(FolioTheme.danger)
                }
            }
            Section {
                Picker("还款账户", selection: $source) {
                    Text("请选择").tag("")
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                }.accessibilityIdentifier("payment.payer")
                if let payer {
                    PlanValueLine("账户余额", amount: Yuan.format(payer.balanceFen))
                    if payer.heldFen > 0 {
                        PlanValueLine("扣除冻结款后可还", amount: Yuan.format(payer.availableToPayFen))
                    }
                    if amount > payer.availableToPayFen {
                        Text("还款账户余额不足。").font(.footnote).foregroundStyle(FolioTheme.danger)
                    }
                }
                DatePicker("还款时间", selection: $date, in: ...Date()).accessibilityIdentifier("payment.date")
            } footer: {
                if BusinessDay.local(date) < bill.closesOn || payer?.includesInOpening(date) == true
                    || card.includesInOpening(date)
                {
                    Text("请核对出账日和两个账户的开账时间。").foregroundStyle(FolioTheme.danger)
                } else {
                    Text("实际还款后再登记。还款会减少现金和欠款，不会重复计入支出。")
                }
            }
        } save: { store in
            try await store.repay(statementID: bill.id, from: source, amountFen: amount, requestID: request, date: date)
        }
    }
}
