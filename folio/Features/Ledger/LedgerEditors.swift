import SwiftUI

struct AccountEditor: View {
    @State var kind: AccountKind
    @State private var name = ""
    @State private var value = ""
    @State private var openingDay = Date()
    @State private var request = UUID()

    var body: some View {
        LedgerForm(
            title: "添加账户",
            canSave: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Yuan.parse(value) != nil
        ) {
            Section {
                TextField("账户名称，例如招商银行卡", text: $name)
                    .accessibilityIdentifier("account.name")
                Picker("类型", selection: $kind) {
                    ForEach(AccountKind.cashKinds, id: \.self) { option in
                        Label(option.title, systemImage: option.symbol).tag(option)
                    }
                }
                .accessibilityIdentifier("account.kind")
            }
            Section {
                AmountInput(text: $value, id: "account.balance")
                DatePicker("开账日期", selection: $openingDay, in: ...Date(), displayedComponents: .date)
                    .accessibilityIdentifier("account.day")
            } header: {
                Text("期初余额")
            } footer: {
                Text("填入开始记账时的余额，零余额请填 0。已经包含在余额里的收支无需再记。")
            }
        } save: { store in
            guard let fen = Yuan.parse(value) else { throw LedgerError.invalidAmount }
            try await store.addAccount(name: name, kind: kind, openingFen: fen, requestID: request, date: openingDay)
        }
    }
}

struct EntryEditor: View {
    private enum Field { case amount, memo }
    @FocusState private var focused: Field?
    let accounts: [LedgerAccount]
    @State private var kind: EntryKind = .expense
    @State private var amount = ""
    @State private var accountID: String
    @State private var destination: String
    @State private var category = ""
    @State private var channel = ""
    @State private var memo = ""
    @State private var date = Date()
    @State private var request = UUID()

    init(accounts: [LedgerAccount]) {
        self.accounts = accounts
        _accountID = State(initialValue: accounts.first?.id ?? "")
        _destination = State(initialValue: accounts.dropFirst().first?.id ?? "")
    }

    private var valid: Bool {
        guard let fen = Yuan.parse(amount), fen > 0, !accountID.isEmpty else { return false }
        return kind != .transfer || (!destination.isEmpty && accountID != destination)
    }

    var body: some View {
        LedgerForm(title: "记一笔", canSave: valid) {
            Section {
                Picker("交易类型", selection: $kind) {
                    ForEach([EntryKind.expense, .income, .transfer], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) {
                    focused = nil
                    category = ""
                }
                AmountInput(text: $amount, id: "entry.amount")
                    .focused($focused, equals: .amount)
                TextField("商户或备注（选填）", text: $memo)
                    .focused($focused, equals: .memo)
                    .submitLabel(.done)
                    .onSubmit { focused = nil }
                    .accessibilityIdentifier("entry.memo")
            }
            Section {
                Picker(kind == .transfer ? "转出账户" : "账户", selection: $accountID) {
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                }
                .accessibilityIdentifier("entry.account")
                .onChange(of: accountID) { old, new in
                    focused = nil
                    if destination == new { destination = old }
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
            try await store.record(draft, requestID: request, date: date)
        }
    }
}

private struct AmountInput: View {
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

private struct LedgerForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @State private var issue: String?
    let title: String
    let canSave: Bool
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
                    Button("保存") {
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
