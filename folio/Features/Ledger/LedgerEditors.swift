import SwiftUI

struct EntryEditor: View {
    private enum Field { case amount, memo }
    @FocusState private var focused: Field?
    let accounts: [LedgerAccount]
    let credits: [CreditAccount]
    private let bills: [PlannedBill]
    @AppStorage("maskAmounts") private var hidden = false
    @State private var selectedBill: PlannedBill?
    @State private var kind: EntryKind = .expense
    @State private var amount = ""
    @State private var accountID: String
    @State private var destination: String
    @State private var category = ""
    @State private var channel = ""
    @State private var memo = ""
    @State private var date = Date()
    @State private var request = UUID()

    init(snapshot: LedgerSnapshot, initialID: String? = nil) {
        accounts = snapshot.accounts
        credits = snapshot.creditAccounts
        bills = snapshot.plan.bills
        let source = initialID ?? snapshot.accounts.first?.id ?? snapshot.creditAccounts.first?.id ?? ""
        _accountID = State(initialValue: source)
        _destination = State(initialValue: snapshot.accounts.first(where: { $0.id != source })?.id ?? "")
        _channel = State(
            initialValue: snapshot.creditAccounts.first(where: { $0.id == source })?.kind == .payLater ? "支付宝" : "")
    }

    private var card: CreditAccount? {
        credits.first(where: { $0.id == accountID })
    }

    private var matches: [PlannedBill] {
        guard !hidden, kind == .expense, let fen = Yuan.parse(amount), fen > 0 else { return [] }
        return bills.filter { $0.amountFen == fen }
    }

    private var valid: Bool {
        guard let fen = Yuan.parse(amount), fen > 0, !accountID.isEmpty else { return false }
        if kind == .expense { return true }
        guard accounts.contains(where: { $0.id == accountID }) else { return false }
        return kind != .transfer || (accountID != destination && accounts.contains(where: { $0.id == destination }))
    }

    var body: some View {
        LedgerForm(title: "记一笔", canSave: valid) {
            Section {
                if !accounts.isEmpty {
                    Picker("交易类型", selection: $kind) {
                        ForEach([EntryKind.expense, .income, .transfer], id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: kind) {
                        focused = nil
                        selectedBill = nil
                        category = ""
                        if kind != .expense, card != nil { accountID = accounts.first?.id ?? "" }
                    }
                } else {
                    Label("信用消费", systemImage: "creditcard")
                }
                AmountInput(text: $amount, id: "entry.amount")
                    .focused($focused, equals: .amount)
                    .onChange(of: amount) { selectedBill = nil }
                TextField("商户或备注（选填）", text: $memo)
                    .focused($focused, equals: .memo)
                    .submitLabel(.done)
                    .onSubmit { focused = nil }
                    .accessibilityIdentifier("entry.memo")
            }
            if !matches.isEmpty {
                Section {
                    ForEach(matches) { bill in
                        let active = selectedBill?.id == bill.id
                        Button {
                            focused = nil
                            selectedBill = active ? nil : bill
                        } label: {
                            HStack {
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(active ? Color.blue : .secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("同时结清「\(bill.name)」")
                                    Text(
                                        [bill.dueOn, accounts.first { $0.id == bill.accountID }?.name]
                                            .compactMap { $0 }.joined(separator: " · ")
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("entry.bill.\(bill.name)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                } header: {
                    Text("有同额待付")
                } footer: {
                    Text("确认是同一笔再勾选。保存后只记一次支出，使用下方的实际付款账户。")
                }
            }
            Section {
                Picker(kind == .transfer ? "转出账户" : "账户", selection: $accountID) {
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                    if kind == .expense {
                        ForEach(credits) { Text($0.name).tag($0.id) }
                    }
                }
                .accessibilityIdentifier("entry.account")
                .onChange(of: accountID) { old, new in
                    focused = nil
                    if destination == new {
                        destination =
                            accounts.first(where: { $0.id == old })?.id
                            ?? accounts.first(where: { $0.id != new })?.id ?? ""
                    }
                    if card?.kind == .payLater && channel.isEmpty {
                        channel = "支付宝"
                    } else if credits.first(where: { $0.id == old })?.kind == .payLater && channel == "支付宝" {
                        channel = ""
                    }
                }
                if kind == .transfer {
                    if accounts.count > 1 {
                        Picker("转入账户", selection: $destination) {
                            ForEach(accounts.filter { $0.id != accountID }) { Text($0.name).tag($0.id) }
                        }
                        .accessibilityIdentifier("entry.destination")
                    } else {
                        Text("请先在首页添加另一个账户。").foregroundStyle(.secondary)
                    }
                } else {
                    Picker("分类", selection: $category) {
                        Text("未分类").tag("")
                        ForEach(kind.categories, id: \.self) { Text($0).tag($0) }
                    }
                    .accessibilityIdentifier("entry.category")
                    .onChange(of: category) { focused = nil }
                }
                Picker("渠道", selection: $channel) {
                    Text("未指定").tag("")
                    ForEach(["支付宝", "微信支付", "云闪付", "银行", "现金", "其他"], id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("entry.channel")
                .onChange(of: channel) { focused = nil }
                DatePicker("时间", selection: $date, in: ...Date())
                    .accessibilityIdentifier("entry.date")
            } footer: {
                if kind == .transfer {
                    Text("只调整两个账户的余额，不计入收支。")
                } else if card != nil {
                    Text("消费会增加未出账欠款。还款时才减少现金，不重复计算支出。")
                } else {
                    Text("通过支付宝绑定银行卡付款时，账户选银行卡，渠道选支付宝。")
                }
            }
        } save: { store in
            guard let fen = Yuan.parse(amount), fen > 0 else { throw LedgerError.invalidAmount }
            let draft = EntryDraft(
                kind: kind, amountFen: fen, accountID: accountID,
                destinationID: kind == .transfer ? destination : nil,
                channel: channel, memo: memo, category: kind == .transfer ? nil : category)
            try await store.record(draft, requestID: request, date: date, settling: selectedBill)
        }
    }
}

struct AmountInput: View {
    @Binding var text: String
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("¥").foregroundStyle(.secondary)
                TextField("0.00", text: $text)
                    .accessibilityLabel("金额")
                    .accessibilityIdentifier(id)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
            }
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .padding(.vertical, 8)
            if !text.isEmpty && Yuan.parse(text) == nil {
                Text("请输入有效金额，最多两位小数。").font(.footnote).foregroundStyle(.red)
            }
        }
    }
}

struct LedgerForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @State private var issue: String?
    let title: String
    let canSave: Bool
    var saveTitle = "保存"
    @ViewBuilder let fields: () -> Fields
    let save: @MainActor (LedgerStore) async throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                fields()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .disabled(session.saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(session.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) {
                        Task {
                            do {
                                try await session.save(save)
                                dismiss()
                            } catch {
                                issue = messageForLedgerError(error)
                            }
                        }
                    }
                    .accessibilityIdentifier("editor.save")
                    .disabled(!canSave || session.saving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .alert("未能保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
    }
}
