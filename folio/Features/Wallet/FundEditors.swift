import SwiftUI

struct FundEditor: View {
    let snapshot: LedgerSnapshot
    let purchase: LedgerEntry?
    private let fixedAccount: String?
    @State private var accountID: String
    @State private var kind: FundKind
    @State private var merchant: String
    @State private var value = ""
    @State private var date = Date()
    @State private var hasExpectedDay = false
    @State private var expected = Date()
    @State private var provider: StatementSource?
    @State private var order = ""
    @State private var billID = ""
    @State private var request = UUID()

    init(snapshot: LedgerSnapshot, accountID: String?, purchase: LedgerEntry? = nil) {
        self.snapshot = snapshot
        self.purchase = purchase
        fixedAccount = accountID
        let accounts = snapshot.balanceAccounts
        _accountID = State(initialValue: accountID ?? (accounts.count == 1 ? accounts[0].id : ""))
        _kind = State(initialValue: purchase == nil ? .hold : .refund)
        _merchant = State(initialValue: purchase?.title ?? "")
    }

    private var kinds: [FundKind] {
        let cash = snapshot.accounts.contains { fixedAccount == nil || fixedAccount == $0.id }
        return FundKind.allCases.filter { $0 != .refund && (cash || ($0 != .deposit && $0 != .income)) }
    }

    private var accounts: [BalanceAccount] {
        snapshot.balanceAccounts.filter { !$0.kind.isCredit || (kind != .income && kind != .deposit) }
    }

    private var account: BalanceAccount? { accounts.first { $0.id == accountID } }
    private var amount: Int64 { Yuan.parse(value) ?? 0 }

    private var bills: [PlannedBill] {
        guard kind == .expense, !accountID.isEmpty, amount > 0 else { return [] }
        return snapshot.plan.bills.filter {
            $0.amountFen == amount && ($0.accountID == nil || $0.accountID == accountID)
        }
    }

    private var note: String {
        switch kind {
        case .hold, .preauthorization:
            account?.kind.isCredit == true ? "先占用信用额度，确认扣款后再预计还款。" : "冻结期间可用现金减少，账面余额和支出保持不变。"
        case .deposit: "用于已经实际付出的押金。现金会转为待退押金，商户最终扣下的部分才计入支出。"
        case .expense:
            account?.kind.isCredit == true ? "占用信用额度并预计还款，结算时再记支出和欠款。" : "先占用可用现金，结算后再记支出。"
        case .income: "实际到账后再增加余额和收入。"
        case .refund: "仅跟踪退款进度，实际到账后才冲减原消费。"
        }
    }

    private var problem: String? {
        if merchant.unicodeScalars.count > 80 { return "商户或事项最多 80 个字符。" }
        if !value.isEmpty && Yuan.parse(value) == 0 { return "金额需大于零。" }
        if let purchase {
            if amount > purchase.amountFen - purchase.refundedFen { return "退款不能超过剩余可退金额。" }
            if date < purchase.occurredAt { return "退款申请时间不能早于原消费。" }
        }
        if account?.includesInOpening(date) == true { return LedgerError.beforeOpening.errorDescription }
        if provider != nil, let order = cleaned(order), StatementValues.externalID(order) == nil {
            return "请填写账单中完整的交易流水号。"
        }
        return nil
    }

    var body: some View {
        let valid =
            account != nil && amount > 0 && cleaned(merchant) != nil && problem == nil
            && (provider == nil || cleaned(order) != nil)
        LedgerForm(title: purchase == nil ? "新增跟踪" : "跟踪退款", canSave: valid, saveTitle: "开始跟踪") {
            Section {
                if let purchase {
                    LabeledContent("原消费", value: purchase.title)
                    let remaining = purchase.amountFen - purchase.refundedFen
                    PlanValueLine("剩余可退", amount: Yuan.format(remaining))
                    Button("填入剩余可退金额") { value = Yuan.input(remaining) }
                        .accessibilityIdentifier("fund.refundFull")
                } else {
                    Picker("类型", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("fund.kind")
                }
                if fixedAccount == nil {
                    Picker("账户", selection: $accountID) {
                        Text("请选择").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("fund.account")
                } else {
                    LabeledContent("账户", value: account?.name ?? "账户已变化")
                }
                TextField("商户或事项", text: $merchant).accessibilityIdentifier("fund.merchant")
                AmountInput(text: $value, id: "fund.amount")
            } footer: {
                Text(note)
            }
            if !bills.isEmpty {
                Section {
                    Picker("关联待付", selection: $billID) {
                        Text("不关联").tag("")
                        ForEach(bills) { Text("\($0.name) · \($0.dueOn)").tag($0.id) }
                    }.accessibilityIdentifier("fund.bill")
                } footer: {
                    Text("同一笔待付只预留一次。结算时同步结清，取消时恢复待付。")
                }
            }
            Section {
                DatePicker("发生时间", selection: $date, in: ...Date()).accessibilityIdentifier("fund.date")
                Toggle("设置预计日期", isOn: $hasExpectedDay).accessibilityIdentifier("fund.expectedToggle")
                if hasExpectedDay {
                    DatePicker(
                        "预计日期", selection: $expected, in: Calendar.current.startOfDay(for: date)...,
                        displayedComponents: .date
                    ).accessibilityIdentifier("fund.expected")
                }
            }
            if kind != .deposit {
                Section {
                    Picker("账单来源", selection: $provider) {
                        Text("不指定").tag(StatementSource?.none)
                        ForEach(StatementSource.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("fund.provider")
                    if provider != nil {
                        TextField(kind == .refund ? "退款流水号" : "交易流水号", text: $order)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("fund.order")
                    }
                } header: {
                    Text("正式账单核销（选填）")
                } footer: {
                    Text("填写平台和对应流水号，导入正式账单时可自动核销。仅保存流水号摘要。")
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(FolioTheme.danger) }
        } save: { store in
            _ = try await store.trackFunds(
                kind: kind, accountID: accountID, merchant: merchant, amountFen: amount, expenseID: purchase?.id,
                expectedOn: hasExpectedDay ? BusinessDay.local(expected) : nil,
                provider: provider, order: provider == nil ? nil : cleaned(order),
                bill: bills.first { $0.id == billID }, requestID: request, date: date)
        }
        .onChange(of: accountID) { billID = "" }
        .onChange(of: amount) { billID = "" }
        .onChange(of: kind) {
            billID = ""
            if account == nil { accountID = accounts.count == 1 ? accounts[0].id : "" }
            if kind == .deposit { provider = nil }
        }
        .onChange(of: provider) { order = "" }
        .onChange(of: date) { if BusinessDay.local(expected) < BusinessDay.local(date) { expected = date } }
        .privacySensitive()
    }
}

extension FundItem {
    func actionTitle(_ action: FundAction) -> String {
        switch action {
        case .processing: kind == .refund ? "标记为退款处理中" : "确认已扣款，等待结算"
        case .failed: "关闭未到账退款"
        case .released:
            switch kind {
            case .deposit: "确认押金全额退回"
            case .income, .expense: "取消跟踪"
            default: "解除冻结"
            }
        case .settled:
            switch kind {
            case .deposit: "登记押金扣款"
            case .income: "确认收入到账"
            case .refund: "确认退款到账"
            default: "确认结算"
            }
        }
    }
}

struct FundActionEditor: View {
    @Environment(LedgerSession.self) private var session
    let item: FundItem
    let action: FundAction
    let request: UUID
    private let matches: [LedgerEntry]
    @State private var linking: Bool
    @State private var entryID = ""
    @State private var value: String
    @State private var date = Date()

    init(snapshot: LedgerSnapshot, item: FundItem, action: FundAction, request: UUID) {
        self.item = item
        self.action = action
        self.request = request
        let canLink = action == .settled && item.kind != .refund
        let choices =
            canLink
            ? snapshot.entries.filter {
                $0.draft.accountID == item.accountID && $0.kind == item.kind.entryKind
                    && !$0.isReversed && !$0.historical && !$0.settlesFund
                    && $0.businessDay >= item.businessDay && item.accepts($0.amountFen)
                    && (item.billID == nil || ($0.linkedWish == nil && $0.linkedBill == nil))
            } : []
        matches = choices
        _linking = State(initialValue: !choices.isEmpty)
        _value = State(initialValue: item.kind == .deposit ? "" : Yuan.input(item.remainingFen))
    }

    private var selected: LedgerEntry? { matches.first { $0.id == entryID } }
    private var amount: Int64 { linking ? selected?.amountFen ?? 0 : Yuan.parse(value) ?? 0 }

    private var note: String {
        switch action {
        case .failed: return "关闭尚未到账的部分，已到账退款保留。"
        case .processing:
            return item.kind == .refund ? "仅更新进度，金额到账后再登记退款。" : "继续保留原占用，信用账户会按已确认的扣款预计还款。"
        case .released:
            if item.billID != nil { return "结束跟踪并恢复原待付，不产生支出。" }
            switch item.kind {
            case .deposit: return "全部押金将退回原账户，不计收入。"
            case .income: return "结束这笔跟踪，账户余额保持不变。"
            default: return "释放原占用，结束这笔跟踪，不产生支出。"
            }
        case .settled:
            if linking && selected == nil { return "关联同一账户已记过的流水，避免重复记账。" }
            if amount <= 0 || amount > item.remainingFen { return "金额需大于零，且不超过待处理金额。" }
            if item.billID != nil { return "需按待付原金额结清。如果金额有变化，请先取消跟踪并核对待付。" }
            let rest = item.remainingFen - amount
            switch item.kind {
            case .refund: return rest > 0 ? "本次到账冲减原消费，剩余 \(Yuan.format(rest)) 继续跟踪。" : "到账金额冲减原消费，结束跟踪。"
            case .deposit:
                return linking
                    ? "沿用这笔消费，结清押金后实际退回 \(Yuan.format(rest))。"
                    : "扣款计入支出，剩余 \(Yuan.format(rest)) 退回原账户。"
            case .income: return "按实际到账金额结清，差额不再跟踪。"
            default: return "按实际金额结清，剩余占用将一并释放。"
            }
        }
    }

    var body: some View {
        let beforeStart = !linking && BusinessDay.local(date) < item.businessDay
        let valid = !beforeStart && (action != .settled || item.accepts(amount))
        LedgerForm(title: item.actionTitle(action), canSave: valid, saveTitle: linking ? "确认关联" : "确认") {
            Section {
                LabeledContent("商户或事项", value: item.merchant)
                PlanValueLine("待处理金额", amount: Yuan.format(item.remainingFen))
            }
            if !matches.isEmpty {
                Picker("处理方式", selection: $linking) {
                    Text("关联已有流水").tag(true)
                    Text("新增流水").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("fund.mode")
            }
            Section {
                if linking {
                    ForEach(matches) { entry in
                        Button {
                            entryID = entry.id
                        } label: {
                            FolioLedgerLine(
                                symbol: entryID == entry.id ? "checkmark.circle.fill" : "circle",
                                tint: FolioTheme.accent
                            ) {
                                Text(entry.title).font(FolioFont.headline)
                                Text(entry.localTimeLabel).font(FolioFont.caption).foregroundStyle(
                                    FolioTheme.secondaryText)
                            } value: {
                                FolioLedgerAmount(Yuan.format(entry.amountFen))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(entryID == entry.id ? .isSelected : [])
                        .accessibilityIdentifier("fund.match")
                    }
                } else {
                    if action == .settled {
                        if item.kind == .deposit { Text("填写实际扣下的金额").font(FolioFont.detail) }
                        AmountInput(text: $value, id: "fund.settlementAmount")
                    }
                    DatePicker("实际时间", selection: $date, in: ...Date())
                        .accessibilityIdentifier("fund.actionDate")
                }
            } footer: {
                if beforeStart { Text("实际日期不能早于 \(item.businessDay)。").foregroundStyle(FolioTheme.danger) }
                if !linking && !matches.isEmpty { Text("已记过这笔流水时，请优先选择「关联已有流水」。") }
                Text(note)
            }
        } save: { store in
            guard case .ready(let current) = session.state,
                current.fundItems.first(where: { $0.id == item.id }) == item
            else { throw FundError.invalidTransition }
            if action == .settled {
                _ = try await store.settleFund(
                    id: item.id, amountFen: amount, existingEntryID: linking ? entryID : nil,
                    requestID: request, date: linking ? nil : date)
            } else {
                _ = try await store.updateFund(id: item.id, action: action, requestID: request, date: date)
            }
        }
        .privacySensitive()
    }
}
