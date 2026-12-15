import SwiftUI

struct AccountEditor: View {
    let accounts: [LedgerAccount]
    let editingID: String?
    @State private var kind: AccountKind
    @State private var name: String
    @State private var value = ""
    @State private var openingDay = Date()
    @State private var limit: String
    @State private var statementDay: Int
    @State private var paymentDay: Int
    @State private var payFrom: String
    @State private var request = UUID()

    init(kind: AccountKind, accounts: [LedgerAccount], credit: CreditAccount? = nil, cash: LedgerAccount? = nil) {
        self.accounts = accounts
        editingID = credit?.id ?? cash?.id
        _kind = State(initialValue: kind)
        _name = State(initialValue: credit?.name ?? cash?.name ?? (kind == .payLater ? "花呗" : ""))
        _limit = State(initialValue: credit?.limitFen.map(Yuan.input) ?? "")
        _statementDay = State(initialValue: credit?.statementDay ?? (kind == .payLater ? 1 : 10))
        _paymentDay = State(initialValue: credit?.paymentDay ?? (kind == .payLater ? 10 : 25))
        _payFrom = State(initialValue: credit != nil ? (credit?.payFromID ?? "") : (accounts.first?.id ?? ""))
    }

    private var opening: Int64? {
        kind.isCredit && value.isEmpty ? 0 : Yuan.parse(value)
    }

    private var valid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            editingID != nil || opening != nil
        else { return false }
        return !kind.isCredit || limit.isEmpty || (Yuan.parse(limit) ?? 0) > 0
    }

    var body: some View {
        LedgerForm(title: editingID == nil ? "添加账户" : "账户设置", canSave: valid) {
            Section {
                if editingID == nil {
                    Picker("类型", selection: $kind) {
                        ForEach(AccountKind.cashKinds + [.payLater, .creditCard], id: \.self) { option in
                            Label(option.title, systemImage: option.symbol).tag(option)
                        }
                    }
                    .accessibilityIdentifier("account.kind")
                    .onChange(of: kind) { old, new in
                        if name.isEmpty || name == old.title { name = new == .payLater ? "花呗" : "" }
                        if old.isCredit != new.isCredit { value = "" }
                        statementDay = new == .payLater ? 1 : 10
                        paymentDay = new == .payLater ? 10 : 25
                    }
                } else {
                    LabeledContent("类型", value: kind.title)
                }
                TextField(kind.isCredit ? "账户名称，例如招行信用卡" : "账户名称，例如招商银行卡", text: $name)
                    .accessibilityIdentifier("account.name")
            }
            if editingID == nil {
                Section {
                    AmountInput(text: $value, id: "account.balance")
                    DatePicker("开账日期", selection: $openingDay, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier("account.day")
                } header: {
                    Text(kind.isCredit ? "期初欠款" : "期初余额")
                } footer: {
                    Text(kind.isCredit ? "已有欠款会列入未出账，不计入消费。没有欠款可留空。" : "填入开始记账时的余额，零余额请填 0。已经包含在余额里的收支无需再记。")
                }
            }
            if kind.isCredit { terms }
        } save: { store in
            let terms = CreditTerms(
                limitFen: Yuan.parse(limit), statementDay: statementDay, paymentDay: paymentDay,
                payFromID: payFrom.isEmpty ? nil : payFrom)
            if let editingID {
                try await store.updateAccount(
                    accountID: editingID, name: name, credit: kind.isCredit ? terms : nil, requestID: request)
            } else if let opening {
                if kind.isCredit {
                    try await store.addCreditAccount(
                        name: name, kind: kind, limitFen: terms.limitFen, statementDay: statementDay,
                        paymentDay: paymentDay, payFromID: terms.payFromID, openingDebtFen: opening, requestID: request,
                        date: openingDay)
                } else {
                    try await store.addAccount(
                        name: name, kind: kind, openingFen: opening, requestID: request, date: openingDay)
                }
            } else {
                throw LedgerError.invalidAmount
            }
        }
    }

    private var terms: some View {
        Section {
            HStack {
                Text("信用额度")
                Spacer()
                TextField("选填，单位元", text: $limit)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("account.limit")
            }
            if !limit.isEmpty && (Yuan.parse(limit) ?? 0) == 0 {
                Text("额度需大于零，最多两位小数。").font(.footnote).foregroundStyle(.red)
            }
            dayPicker("账单日", day: $statementDay).accessibilityIdentifier("account.closeDay")
            dayPicker("还款日", day: $paymentDay).accessibilityIdentifier("account.payDay")
            Picker("默认还款账户", selection: $payFrom) {
                Text("每次选择").tag("")
                ForEach(accounts) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("account.payer")
        } header: {
            Text("账单与还款")
        } footer: {
            Text("请按实际账单设置日期。短月自动取月末，出账时仍可调整。默认账户仅用于记账，不会自动扣款。")
        }
    }

    private func dayPicker(_ title: String, day: Binding<Int>) -> some View {
        Picker(title, selection: day) {
            ForEach(1...31, id: \.self) { n in Text("每月 \(n) 日").tag(n) }
        }
    }
}
