import SwiftUI

struct SavingsMoneyEditor: View {
    enum Mode: String {
        case reserve = "原卡预留"
        case transfer = "关联已有转账"
        case withdraw = "取出储蓄"

        var saveTitle: String {
            switch self {
            case .reserve: "确认预留"
            case .transfer: "确认关联"
            case .withdraw: "确认取出"
            }
        }
    }

    let goal: SavingsGoal
    let snapshot: LedgerSnapshot
    let mode: Mode
    private let accounts: [LedgerAccount]
    private let transfers: [LedgerEntry]
    private let fixedTransfer: Bool
    private let funding: FundingOffer?
    @State private var accountID: String
    @State private var transferID = ""
    @State private var amount: String
    @State private var request = UUID()

    init(
        goal: SavingsGoal, snapshot: LedgerSnapshot, mode: Mode, initialFen: Int64? = nil,
        entry: LedgerEntry? = nil, funding: FundingOffer? = nil
    ) {
        self.goal = goal
        self.snapshot = snapshot
        self.mode = mode
        self.funding = funding
        accounts = snapshot.accounts.filter { mode != .withdraw || goal.positions[$0.id] != nil }
        fixedTransfer = entry != nil
        transfers = entry.map { [$0] } ?? (mode == .reserve ? [] : snapshot.savings.transfers(for: goal, in: snapshot))
        let preferred: LedgerAccount?
        let amount: Int64?
        if let funding {
            preferred = accounts.max { funding.roomFen(in: $0.id) < funding.roomFen(in: $1.id) }
            amount = preferred.map { funding.roomFen(in: $0.id) }
        } else {
            preferred = accounts.first {
                mode == .withdraw || $0.availableToPayFen - snapshot.savings.reservedFen(in: $0.id) >= (initialFen ?? 1)
            }
            amount = initialFen
        }
        _accountID = State(initialValue: entry?.draft.accountID ?? (preferred ?? accounts.first)?.id ?? "")
        _transferID = State(initialValue: entry?.id ?? "")
        _amount = State(initialValue: amount.map(Yuan.input) ?? "")
    }

    private var options: [LedgerEntry] {
        mode == .withdraw ? transfers.filter { $0.draft.accountID == accountID } : transfers
    }

    private var transfer: LedgerEntry? { options.first { $0.id == transferID } }

    private var existing: Int64 {
        let source = mode == .transfer ? transfer?.draft.accountID : accountID
        return source.flatMap { goal.positions[$0] } ?? 0
    }

    private var accountRoom: Int64 {
        let destination = mode == .transfer ? transfer?.draft.destinationID : accountID
        guard let account = accounts.first(where: { $0.id == destination }) else { return 0 }
        return max(0, account.availableToPayFen - snapshot.savings.reservedFen(in: account.id))
    }

    private var transferLimit: Int64 {
        guard let transfer, let source = snapshot.accounts.first(where: { $0.id == transfer.draft.accountID }) else {
            return 0
        }
        return SavingsBook.transferLimit(
            unassignedFen: transfer.unassignedTransferFen, source: source,
            reservedFen: snapshot.savings.reservedFen(in: source.id), goal: goal)
    }

    private var maximum: Int64 {
        switch mode {
        case .withdraw:
            return min(existing, transfer?.unassignedTransferFen ?? existing)
        case .reserve:
            return min(accountRoom, goal.maximumAddition(in: snapshot.plan), funding?.roomFen(in: accountID) ?? .max)
        case .transfer:
            let room = min(accountRoom, transferLimit)
            let moved = min(room, existing)
            return moved + min(room - moved, goal.maximumAddition(in: snapshot.plan))
        }
    }

    private var validAmount: Int64? {
        guard let value = Yuan.parse(amount), value > 0, value <= maximum else { return nil }
        return value
    }

    var body: some View {
        LedgerForm(title: mode.rawValue, canSave: validAmount != nil, saveTitle: mode.saveTitle) {
            Section {
                if mode != .transfer && !fixedTransfer {
                    Picker(mode == .reserve ? "存放账户" : "从哪里取出", selection: $accountID) {
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("savings.account")
                    .onChange(of: accountID) { transferID = "" }
                }
                if mode != .reserve {
                    transferPicker
                        .onChange(of: transferID, initial: true) {
                            guard transfer != nil else { return }
                            let value = mode == .transfer && existing > 0 ? min(existing, maximum) : maximum
                            amount = value > 0 ? Yuan.input(value) : ""
                        }
                }
            } header: {
                Text(goal.draft.name)
            } footer: {
                Text(instructions)
            }
            if mode != .transfer || transfer != nil {
                Section {
                    AmountInput(text: $amount, id: "savings.amount").privacySensitive()
                    HStack {
                        FolioLedgerAmount("最多 \(Yuan.format(maximum))")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                        Spacer()
                        Button { amount = Yuan.input(maximum) } label: {
                            Text("全部").font(FolioFont.detail.weight(.semibold))
                                .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("savings.maximum")
                        .disabled(maximum == 0)
                    }
                } header: {
                    Text(mode == .transfer ? "本次关联金额" : (mode == .reserve ? "预留金额" : "取出金额"))
                } footer: {
                    if let note = amountNote {
                        Text(note).foregroundStyle(FolioTheme.warning)
                    }
                }
                if let value = validAmount { preview(value) }
            }
        } save: { store in
            guard let value = validAmount else { throw SavingsError.invalidAmount }
            let movement: SavingsMovement
            switch mode {
            case .reserve: movement = .reserve(accountID: accountID, amountFen: value)
            case .transfer:
                guard let transfer else { throw SavingsError.invalidTransfer }
                movement = .transfer(entryID: transfer.id, amountFen: value, movedFen: min(existing, value))
            case .withdraw: movement = .withdraw(accountID: accountID, amountFen: value, transferID: transfer?.id)
            }
            try await store.applySavings(movement, to: goal, requestID: request, funding: funding)
        }
    }

    @ViewBuilder
    private var transferPicker: some View {
        if fixedTransfer, let transfer {
            SavingsTransferLabel(entry: transfer)
        } else if options.isEmpty {
            Text(mode == .transfer ? "暂无可关联的转账" : "该账户暂无可关联的转回流水")
                .foregroundStyle(.secondary)
        } else {
            NavigationLink {
                SavingsTransferPicker(entries: options, withdrawal: mode == .withdraw, selectedID: $transferID)
            } label: {
                if let transfer {
                    SavingsTransferLabel(entry: transfer)
                } else {
                    LabeledContent(
                        mode == .transfer ? "转账流水" : "转回流水（选填）", value: mode == .transfer ? "请选择" : "不关联")
                }
            }
            .accessibilityIdentifier("savings.pickTransfer")
        }
    }

    private var instructions: String {
        switch mode {
        case .reserve:
            if let funding {
                "本次方案上限 \(Yuan.format(funding.maximumFen))。已为这张卡的待付款和储蓄留足余额。只在账本中预留，不转账。"
            } else {
                "钱留在原账户，银行余额不变。可支配金额会减少同样的数额。"
            }
        case .transfer:
            if transfer != nil {
                "先转存本目标在转出账户的已有预留。只有超出的部分会减少可支配金额。"
            } else if options.isEmpty {
                "请先在账本中记录或导入一次账户间转账。已关联本目标的流水可在存取记录中核对。"
            } else {
                "选择一笔已记入账本的转账，也可以只关联其中一部分。"
            }
        case .withdraw:
            "取出会释放预留，增加可支配金额。若钱已转回，可关联对应流水。"
        }
    }

    private var amountNote: String? {
        if mode == .transfer, let transfer, transferLimit < transfer.unassignedTransferFen {
            return SavingsError.otherSavings.errorDescription
        }
        if maximum == 0 {
            if accountRoom == 0 && mode != .withdraw { return "该账户可用于储蓄的余额不足，请核对账户和已有预留。" }
            if goal.reservedFen == goal.draft.targetFen { return "已达成目标，可先调整目标金额。" }
            return "没有可新增的储蓄额度，请核对资金计划。"
        }
        if let value = Yuan.parse(amount), value <= 0 || value > maximum {
            return "请填写大于零且不超过 \(Yuan.format(maximum)) 的金额。"
        }
        return nil
    }

    private func preview(_ value: Int64) -> some View {
        let moved = mode == .transfer ? min(existing, value) : 0
        let change = mode == .withdraw ? -value : value - moved
        return Section {
            if let plan = snapshot.plan.projection {
                LabeledContent("操作后可支配", value: Yuan.format(plan.discretionaryFen - change))
                    .font(FolioFont.headline).foregroundStyle(FolioTheme.text)
                    .accessibilityIdentifier("savings.after")
            }
            if let transfer {
                if mode == .transfer {
                    LabeledContent("已有预留转存", value: Yuan.format(moved)).accessibilityIdentifier("savings.moved")
                    LabeledContent("新增储蓄", value: Yuan.format(change)).accessibilityIdentifier("savings.added")
                }
                if value < transfer.unassignedTransferFen {
                    LabeledContent("保留普通转账", value: Yuan.format(transfer.unassignedTransferFen - value))
                        .accessibilityIdentifier("savings.remainder")
                }
            }
            LabeledContent("操作后已存", value: Yuan.format(goal.reservedFen + change))
        } header: {
            Text("确认前预览")
        } footer: {
            if change == 0 {
                Text("这笔钱已预留。只更新存放账户，可支配金额不变。")
            } else if let plan = snapshot.plan.projection {
                let direction = change > 0 ? "减少" : "增加"
                Text("当前可支配 \(Yuan.format(plan.discretionaryFen))，本次\(direction) \(Yuan.format(abs(change)))。")
                if change > 0 && snapshot.plan.livingCostFen == nil {
                    Text("尚未设置基本生活费，请为日常开销留足余量。")
                }
            } else {
                Text("只更新账本中的储蓄记录，不会操作银行卡。")
            }
        }
        .monospacedDigit()
        .privacySensitive()
    }
}

private struct SavingsTransferPicker: View {
    let entries: [LedgerEntry]
    let withdrawal: Bool
    @Binding var selectedID: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [LedgerEntry] {
        guard !search.isEmpty else { return entries }
        return entries.filter {
            [$0.subtitle, $0.memo ?? "", $0.businessDay, Yuan.input($0.amountFen)]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        List {
            if withdrawal {
                Button("不关联转回流水") { select("") }.accessibilityIdentifier("savings.noTransfer")
                    .listRowBackground(FolioTheme.card)
            }
            ForEach(filtered) { entry in
                Button {
                    select(entry.id)
                } label: {
                    HStack {
                        SavingsTransferLabel(entry: entry)
                        Spacer()
                        if selectedID == entry.id {
                            Image(systemName: "checkmark").foregroundStyle(FolioTheme.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(FolioTheme.card)
                .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                .accessibilityIdentifier("savings.candidate.\(entry.id)")
            }
            if filtered.isEmpty {
                Text("没有符合条件的转账").foregroundStyle(FolioTheme.secondaryText)
                    .listRowBackground(FolioTheme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(FolioTheme.canvas.ignoresSafeArea())
        .navigationTitle(withdrawal ? "选择转回流水" : "选择已有转账")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索账户、金额、日期或备注")
    }

    private func select(_ id: String) {
        selectedID = id
        dismiss()
    }
}

private struct SavingsTransferLabel: View {
    let entry: LedgerEntry

    var body: some View {
        FolioLedgerLine(symbol: "arrow.left.arrow.right", tint: FolioTheme.transfer) {
            Text(entry.subtitle).font(FolioFont.headline)
            Text(entry.localTimeLabel).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            if let memo = entry.memo {
                Text(memo).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText).lineLimit(2)
            }
        } value: {
            FolioLedgerAmount(Yuan.format(entry.amountFen))
                .font(FolioFont.amount).foregroundStyle(FolioTheme.transfer)
            if entry.savingsLinkedFen > 0 {
                FolioLedgerAmount("还可关联 \(Yuan.format(entry.unassignedTransferFen))")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            }
        }
        .privacySensitive()
    }
}
