import SwiftUI

struct ExpenseClaimView: View {
    let expenseID: String
    let partID: String
    @Environment(LedgerSession.self) private var session
    @State private var change: ClaimChange?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state,
                let expense = snapshot.entries.first(where: { $0.id == expenseID && !$0.isReversed }),
                let claim = expense.claims.first(where: { $0.id == partID })
            {
                List {
                    Section {
                        LabeledContent(claim.kind == .advance ? "代付对象" : "报销单位", value: claim.name)
                        LabeledContent("原消费", value: "\(expense.businessDay) · \(expense.title)")
                        PlanValueLine("应收合计", amount: Yuan.format(claim.amountFen))
                        PlanValueLine("已收回", amount: Yuan.format(claim.receivedFen))
                        if claim.closedBy != nil {
                            PlanValueLine("已转为自担", amount: Yuan.format(claim.absorbedFen))
                        }
                        PlanValueLine("剩余待收", amount: Yuan.format(claim.remainingFen), emphasis: true)
                            .accessibilityIdentifier("claim.remaining")
                        if claim.remainingFen > 0, let day = claim.dueOn {
                            let overdue = day < snapshot.plan.window.today
                            LabeledContent(overdue ? "已逾期" : "预计收回日", value: day)
                                .foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
                        }
                    } footer: {
                        Text("应收合计已扣除分摊到本份的退款。未收回的款项不计入可支配金额。")
                    }
                    if claim.remainingFen > 0 {
                        let eligible = snapshot.entries.filter {
                            $0.canReceiveShare && $0.businessDay >= expense.businessDay
                                && $0.businessDay <= snapshot.plan.window.today && $0.amountFen > 0
                                && $0.amountFen <= claim.remainingFen
                        }
                        Section {
                            if !eligible.isEmpty {
                                Button("关联已记的到账流水", systemImage: "link") {
                                    change = .init(
                                        expense: expense, claim: claim, action: .receive(eligible, linking: true))
                                }
                                .accessibilityIdentifier("claim.link")
                            }
                            Button("登记新回款", systemImage: "plus") {
                                change = .init(
                                    expense: expense, claim: claim, action: .receive(eligible, linking: false))
                            }
                            .accessibilityIdentifier("claim.receive")
                            .disabled(snapshot.accounts.isEmpty)
                        } footer: {
                            if snapshot.accounts.isEmpty {
                                Text("登记新回款前请先添加收款账户。")
                            } else if eligible.isEmpty {
                                Text("未找到可关联的收入。请核对到账记录后再登记，可分多次收回。")
                            } else {
                                Text("有 \(eligible.count) 笔收入可选。已记过的到账请直接关联，避免重复增加余额。")
                            }
                        }
                    }
                    if !claim.recoveries.isEmpty {
                        Section {
                            ForEach(claim.recoveries) { receipt in
                                VStack(alignment: .leading, spacing: 6) {
                                    PlanValueLine(receipt.accountName, amount: Yuan.format(receipt.amountFen))
                                    Text("\(receipt.day) · \(receipt.created ? "新登记" : "关联已有流水")")
                                        .font(.footnote).foregroundStyle(FolioTheme.secondaryText)
                                    Button(receipt.created ? "撤销回款" : "解除关联", role: .destructive) {
                                        change = .init(expense: expense, claim: claim, action: .undo(receipt))
                                    }
                                    .buttonStyle(.borderless)
                                    .disabled(claim.closedBy != nil)
                                    .accessibilityIdentifier("claim.undo")
                                }
                            }
                        } header: {
                            Text("回款记录")
                        } footer: {
                            if claim.closedBy != nil { Text("撤销回款或解除关联前，请先恢复待收。") }
                        }
                    }
                    if claim.remainingFen > 0 || claim.closedBy != nil {
                        Section {
                            Button(claim.closedBy == nil ? "剩余由我承担" : "恢复待收") {
                                change = .init(expense: expense, claim: claim, action: .absorb(claim.closedBy == nil))
                            }
                            .accessibilityIdentifier("claim.absorb")
                        }
                    }
                }
                .navigationTitle(claim.kind == .advance ? "代付回款" : "报销进度")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(item: $change) { item in
                    AmountVisibilityGate {
                        switch item.action {
                        case .receive(let candidates, let linking):
                            ClaimReceiptEditor(
                                change: item, candidates: candidates, accounts: snapshot.accounts, linking: linking)
                        case .undo(let receipt):
                            item.undoConfirmation(receipt)
                        case .absorb(let absorbed):
                            item.absorptionConfirmation(absorbed)
                        }
                    }
                }
            } else {
                ContentUnavailableView("这笔待收已变更", systemImage: "arrow.clockwise", description: Text("请返回原消费重新核对。"))
            }
        }
        .privacySensitive()
    }
}

/// Hold the facts the user reviewed until the write transaction verifies them.
private struct ClaimChange: Identifiable {
    enum Action {
        case receive([LedgerEntry], linking: Bool)
        case undo(ExpenseRecovery)
        case absorb(Bool)
    }

    let id = UUID()
    let expense: LedgerEntry
    let claim: ExpenseClaim
    let action: Action

    @MainActor func undoConfirmation(_ receipt: ExpenseRecovery) -> some View {
        let title = receipt.created ? "撤销回款" : "解除关联"
        return LedgerForm(title: title, canSave: true, saveTitle: "确认\(title)") {
            Section {
                LabeledContent("收款账户", value: receipt.accountName)
                LabeledContent("到账日", value: receipt.day)
                PlanValueLine("本次金额", amount: Yuan.format(receipt.amountFen))
                if expense.refundedFen == 0 {
                    PlanValueLine("操作后待收", amount: Yuan.format(claim.remainingFen + receipt.amountFen))
                } else {
                    Text("原消费已有退款。已分配的退款将保留在原份额中。")
                        .font(.footnote).foregroundStyle(FolioTheme.warning)
                }
            } footer: {
                Text(
                    receipt.created
                        ? "同时撤销登记时创建的到账流水，收款账户余额会减少相应金额，收入统计不变。"
                        : "保留原到账流水和账户余额。该笔金额会重新计入收入统计。")
            }
        } save: { store in
            try await store.undoExpenseRecovery(receipt, requestID: id)
        }
    }

    @MainActor func absorptionConfirmation(_ absorb: Bool) -> some View {
        let title = absorb ? "剩余由我承担" : "恢复待收"
        return LedgerForm(title: title, canSave: true, saveTitle: "确认") {
            Section {
                LabeledContent("对方", value: claim.name)
                PlanValueLine(
                    absorb ? "转为个人消费" : "恢复为待收", amount: Yuan.format(absorb ? claim.remainingFen : claim.absorbedFen))
            } footer: {
                Text(
                    absorb
                        ? "这部分将计入原消费日的个人支出和相应预算，不再等待收款。不会再次扣款或增加收入。"
                        : "这部分将从原消费日的个人支出和相应预算中移出，恢复为待收。账户余额不会变化。")
            }
        } save: { store in
            try await store.setClaimAbsorbed(expense, claim: claim, absorbed: absorb, requestID: id)
        }
    }
}

private struct ClaimReceiptEditor: View {
    let change: ClaimChange
    let candidates: [LedgerEntry]
    let accounts: [LedgerAccount]
    @State private var linking: Bool
    @State private var query = ""
    @State private var selectedID = ""
    @State private var accountID: String
    @State private var amount: String
    @State private var date = Date()
    @State private var checked = false

    init(change: ClaimChange, candidates: [LedgerEntry], accounts: [LedgerAccount], linking: Bool) {
        self.change = change
        self.candidates = candidates
        self.accounts = accounts
        _linking = State(initialValue: linking)
        _amount = State(initialValue: Yuan.input(change.claim.remainingFen))
        _accountID = State(initialValue: accounts.count == 1 ? accounts[0].id : "")
    }

    var body: some View {
        let claim = change.claim
        let selected = candidates.first { $0.id == selectedID }
        let account = accounts.first { $0.id == accountID }
        let value = (linking ? selected?.amountFen : Yuan.parse(amount)) ?? 0
        let possible = candidates.filter { $0.amountFen == value && $0.draft.accountID == accountID }
        let validNew =
            account?.includesInOpening(date) == false && BusinessDay.local(date) >= change.expense.businessDay
            && date <= Date() && (possible.isEmpty || checked)
        let valid = value > 0 && value <= claim.remainingFen && (linking ? selected != nil : validNew)
        LedgerForm(title: "核对回款", canSave: valid, saveTitle: linking ? "确认关联" : "确认到账") {
            Section {
                PlanValueLine("\(claim.name) · 待收", amount: Yuan.format(claim.remainingFen))
                if value > 0 && value <= claim.remainingFen {
                    PlanValueLine("本次后待收", amount: Yuan.format(claim.remainingFen - value))
                }
                if !candidates.isEmpty && !accounts.isEmpty {
                    Picker("回款方式", selection: $linking) {
                        Text("关联已有流水").tag(true)
                        Text("登记新回款").tag(false)
                    }.pickerStyle(.segmented)
                }
            }
            if linking {
                existing
            } else {
                Section {
                    AmountInput(text: $amount, id: "claim.amount")
                    if value > claim.remainingFen {
                        Text("金额不能超过剩余待收。").font(.footnote).foregroundStyle(FolioTheme.danger)
                    }
                    Picker("实际收款账户", selection: $accountID) {
                        Text("请选择").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }.accessibilityIdentifier("claim.account")
                    DatePicker("实际到账时间", selection: $date, in: ...Date())
                        .accessibilityIdentifier("claim.date")
                    if BusinessDay.local(date) < change.expense.businessDay {
                        Text("到账日不能早于原消费日。").foregroundStyle(FolioTheme.danger)
                    } else if account?.includesInOpening(date) == true {
                        Text("这笔款项已包含在开账余额里，请核对到账时间和账户。").foregroundStyle(FolioTheme.danger)
                    }
                    if let similar = possible.first {
                        Text("\(similar.businessDay) 在同一账户已有同额收入。若是同一笔，请改用关联已有流水。")
                            .font(.footnote).foregroundStyle(FolioTheme.warning)
                        Toggle("已核对，确实是另一笔到账", isOn: $checked)
                    }
                } footer: {
                    Text("仅登记实际到账的金额。保存后将增加收款账户余额，回款不计入收入。")
                }
            }
        } save: { store in
            guard valid else { throw ExpenseError.invalidReceipt }
            if linking {
                guard let selected else { throw ExpenseError.invalidReceipt }
                try await store.linkExpenseRecovery(
                    change.expense, claim: claim, receipt: selected, requestID: change.id)
            } else {
                try await store.receiveExpense(
                    change.expense, claim: claim, amountFen: value, accountID: accountID, date: date,
                    reviewedDepositIDs: Set(possible.map(\.id)), requestID: change.id)
            }
        }
        .onChange(of: possible.map(\.id)) { checked = false }
        .privacySensitive()
    }

    private var existing: some View {
        let filtered = candidates.filter { $0.matchesLedgerSearch(query) || $0.businessDay.contains(query) }
        return Section {
            TextField("搜索名称、账户或日期", text: $query)
                .onChange(of: query) { selectedID = "" }
            if filtered.isEmpty { Text("未找到匹配的收入").foregroundStyle(FolioTheme.secondaryText) }
            ForEach(filtered) { entry in
                Button {
                    selectedID = entry.id
                } label: {
                    FolioLedgerLine(
                        symbol: selectedID == entry.id ? "checkmark.circle.fill" : "circle", tint: FolioTheme.accent
                    ) {
                        Text(entry.title).font(FolioFont.headline)
                        Text("\(entry.localTimeLabel) · \(entry.accountName)").font(FolioFont.caption)
                    } value: {
                        FolioLedgerAmount(Yuan.format(entry.amountFen))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("claim.candidate")
            }
        } footer: {
            Text("按整笔到账金额关联。账户余额保持不变，关联金额不再计入收入。开账前已到账的款项也可直接关联。")
        }
    }
}
