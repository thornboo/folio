import SwiftUI

struct IncomePlansLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let addAccount: () -> Void

    var body: some View {
        NavigationLink {
            AmountVisibilityGate { IncomePlansView(addAccount: addAccount) }
        } label: {
            FolioLedgerLine(symbol: "calendar.badge.plus", tint: FolioTheme.accent, disclosure: true) {
                Text("收入计划").font(FolioFont.headline)
                Text("工资、兼职、奖金和其他收入")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                if !hidden {
                    let review = snapshot.plannedIncomes.count { $0.needsReview(on: snapshot.plan.window.today) }
                    if review > 0 {
                        Text("\(review) 笔待核对").font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan.incomes")
    }
}

private struct IncomePlansView: View {
    let addAccount: () -> Void
    @Environment(LedgerSession.self) private var session
    @State private var adding = false
    @State private var selection: PlannedIncome?

    var body: some View {
        if case .ready(let snapshot) = session.state {
            let today = snapshot.plan.window.today
            let items = snapshot.plannedIncomes
            List {
                Section {
                    Button("新增收入计划", systemImage: "plus") { adding = true }
                        .accessibilityIdentifier("income.add")
                    if snapshot.accounts.isEmpty {
                        Button("添加现金账户", systemImage: "banknote", action: addAccount)
                    }
                } footer: {
                    Text("计划不会自动入账。到账后请关联已有收入或登记实收金额。已过期或可能已记过的收入不计入预测。")
                }
                if items.isEmpty {
                    ContentUnavailableView("暂无待收收入", systemImage: "calendar")
                }
                rows("待核对", items.filter { $0.needsReview(on: today) }, today: today)
                rows("预计收入", items.filter { !$0.needsReview(on: today) }, today: today)
            }
            .privacySensitive()
            .navigationTitle("收入计划")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $adding) {
                AmountVisibilityGate { IncomePlanEditor(accounts: snapshot.accounts) }
            }
            .sheet(item: $selection) { income in
                AmountVisibilityGate { IncomeSettlement(income: income, snapshot: snapshot) }
            }
        }
    }

    @ViewBuilder private func rows(_ title: String, _ items: [PlannedIncome], today: String) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { income in
                    Button {
                        selection = income
                    } label: {
                        let late = income.dueOn < today
                        FolioLedgerLine(
                            symbol: income.recurrence == .once ? "calendar" : "repeat",
                            tint: late ? FolioTheme.warning : FolioTheme.accent, disclosure: true
                        ) {
                            Text(income.name).font(FolioFont.headline)
                            Text("\(income.dueOn == today ? "今天" : income.dueOn) · \(income.recurrence.title)")
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            if !income.candidateIDs.isEmpty {
                                Text("可能已记过，请先核对").font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
                            } else if late {
                                Text("已过预计到账日").font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
                            }
                        } value: {
                            FolioLedgerAmount(Yuan.format(income.amountFen)).font(FolioFont.amount)
                            Text(income.isVariable ? "预计 · 浮动" : "预计到账")
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("income.item.\(income.name)")
                }
            }
        }
    }
}

private struct IncomePlanEditor: View {
    let accounts: [LedgerAccount]
    @State private var name = ""
    @State private var amount = ""
    @State private var kind: PlannedIncomeKind = .salary
    @State private var variable = false
    @State private var due = Date()
    @State private var recurrence: PlanRecurrence = .monthly
    @State private var accountID = ""
    @State private var request = UUID()

    var body: some View {
        let valid = cleaned(name) != nil && (Yuan.parse(amount) ?? 0) > 0
        LedgerForm(title: "新增收入计划", canSave: valid) {
            Section {
                TextField("名称，例如工资、年终奖", text: $name)
                    .accessibilityLabel("收入名称").accessibilityIdentifier("income.name")
                Picker("收入类型", selection: $kind) {
                    ForEach(PlannedIncomeKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("income.kind")
                .onChange(of: kind) { variable = kind == .partTime || kind == .bonus }
                AmountInput(text: $amount, id: "income.amount")
                Toggle("金额浮动", isOn: $variable).accessibilityIdentifier("income.variable")
            } header: {
                Text("预计收入")
            } footer: {
                Text("填写预计金额，到账后可以按实收金额登记。")
            }
            Section {
                Picker("重复周期", selection: $recurrence) {
                    ForEach(PlanRecurrence.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("income.recurrence")
                DatePicker(recurrence == .once ? "预计到账日" : "首次到账日", selection: $due, displayedComponents: .date)
                    .accessibilityIdentifier("income.due")
                if !accounts.isEmpty {
                    Picker("预计收款账户", selection: $accountID) {
                        Text("暂不指定").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("income.account")
                }
            } footer: {
                if recurrence != .once && recurrence != .weekly {
                    Text("按首次到账日安排，遇到短月取当月最后一天。")
                }
                Text("收入计划不会更改资金计划中的发薪日。")
            }
        } save: { store in
            guard let value = Yuan.parse(amount), valid else { throw PlanningError.invalidAmount }
            _ = try await store.addIncomePlan(
                name: name, amountFen: value, firstDueOn: BusinessDay.local(due),
                accountID: accountID.isEmpty ? nil : accountID, kind: kind, recurrence: recurrence,
                isVariable: variable, requestID: request)
        }
        .privacySensitive()
    }
}

private struct IncomeSettlement: View {
    let income: PlannedIncome
    let snapshot: LedgerSnapshot
    let recommended: [LedgerEntry]
    let other: [LedgerEntry]
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var linking: Bool
    @State private var entryID = ""
    @State private var query = ""
    @State private var browsing = false
    @State private var accountID: String
    @State private var amount: String
    @State private var receivedAt = Date()
    @State private var additional = false
    @State private var cancelling = false
    @State private var issue: String?
    @State private var request = UUID()

    init(income: PlannedIncome, snapshot: LedgerSnapshot) {
        self.income = income
        self.snapshot = snapshot
        let eligible = snapshot.entries.filter(\.canLinkIncome)
        let ids = Set(income.candidateIDs)
        let byID = Dictionary(uniqueKeysWithValues: eligible.filter { ids.contains($0.id) }.map { ($0.id, $0) })
        recommended = income.candidateIDs.compactMap { byID[$0] }
        other = eligible.filter { !ids.contains($0.id) }
        _linking = State(initialValue: !ids.isEmpty)
        _browsing = State(initialValue: ids.isEmpty)
        let preferred = snapshot.accounts.first { $0.id == income.accountID }
        _accountID = State(initialValue: preferred?.id ?? (snapshot.accounts.count == 1 ? snapshot.accounts[0].id : ""))
        _amount = State(initialValue: income.isVariable ? "" : Yuan.input(income.amountFen))
    }

    private var account: LedgerAccount? { snapshot.accounts.first { $0.id == accountID } }
    private var selected: LedgerEntry? { snapshot.entries.first { $0.id == entryID && $0.canLinkIncome } }
    private var valid: Bool {
        guard snapshot.plannedIncomes.contains(income) else { return false }
        if linking { return selected != nil }
        return account?.includesInOpening(receivedAt) == false && (Yuan.parse(amount) ?? 0) > 0
            && (recommended.isEmpty || additional)
    }

    var body: some View {
        LedgerForm(title: "核对收入", canSave: valid, saveTitle: linking ? "确认关联" : "确认到账") {
            Section {
                PlanValueLine(income.name, amount: Yuan.format(income.amountFen), emphasis: true)
                LabeledContent("预计到账日", value: income.dueOn)
                LabeledContent("收入类型", value: "\(income.kind.title) · \(income.recurrence.title)")
                if let name = snapshot.accounts.first(where: { $0.id == income.accountID })?.name {
                    LabeledContent("预计收款账户", value: name)
                }
            }
            if !snapshot.plannedIncomes.contains(income) {
                Text(IncomePlanError.stale.localizedDescription).foregroundStyle(FolioTheme.warning)
            } else {
                if !recommended.isEmpty || !other.isEmpty {
                    Picker("处理方式", selection: $linking) {
                        Text("关联已有收入").tag(true)
                        Text("登记新收入").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("income.mode")
                }
                if linking {
                    existing
                } else {
                    receipt
                }
                cancellation
            }
        } save: { store in
            guard case .ready(let current) = session.state, current.plannedIncomes.contains(income) else {
                throw IncomePlanError.stale
            }
            if linking {
                try await store.linkIncome(income, to: entryID, requestID: request)
            } else {
                guard valid, let value = Yuan.parse(amount) else { throw IncomePlanError.invalidReceipt }
                _ = try await store.receiveIncome(
                    income, into: accountID, amountFen: value, requestID: request, date: receivedAt)
            }
        }
        .privacySensitive()
        .alert("未能更新收入计划", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    @ViewBuilder private var existing: some View {
        if !recommended.isEmpty {
            Section {
                ForEach(recommended) { match($0) }
            } header: {
                Text("可能已记过的收入")
            } footer: {
                Text("核对到账时间、账户和金额后再关联。关联沿用原流水，不会再增加余额。")
            }
        }
        if !other.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $browsing) {
                    TextField("搜索名称、账户或日期", text: $query)
                        .accessibilityIdentifier("income.search")
                        .onChange(of: query) { entryID = "" }
                    let filtered = other.filter { $0.matchesLedgerSearch(query) || $0.businessDay.contains(query) }
                    if filtered.isEmpty {
                        Text("未找到匹配的收入").foregroundStyle(FolioTheme.secondaryText)
                    }
                    ForEach(filtered) { match($0) }
                } label: {
                    if let selected, !income.candidateIDs.contains(selected.id) {
                        PlanValueLine(
                            "\(selected.title) · \(selected.businessDay)", amount: Yuan.format(selected.amountFen))
                    } else {
                        Text(recommended.isEmpty ? "选择已记过的收入" : "其他未关联的收入")
                    }
                }
                .accessibilityIdentifier("income.other")
            } footer: {
                Text("按所选流水的实际金额结清本期，不会重复记账。")
            }
        }
    }

    private func match(_ entry: LedgerEntry) -> some View {
        Button {
            entryID = entry.id
            browsing = false
        } label: {
            FolioLedgerLine(symbol: entryID == entry.id ? "checkmark.circle.fill" : "circle", tint: FolioTheme.accent) {
                Text(entry.title).font(FolioFont.headline)
                Text("\(entry.localTimeLabel) · \(entry.accountName)")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(Yuan.format(entry.amountFen)).font(FolioFont.amount)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(entryID == entry.id ? .isSelected : [])
        .accessibilityIdentifier("income.match")
    }

    private var receipt: some View {
        Section {
            if !recommended.isEmpty {
                Label("已有疑似到账流水，建议先关联。继续登记会额外增加一笔收入。", systemImage: "exclamationmark.triangle")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                Toggle("已核对，确实是另一笔到账", isOn: $additional)
                    .accessibilityIdentifier("income.additional")
            }
            AmountInput(text: $amount, id: "income.actualAmount")
            Picker("实际收款账户", selection: $accountID) {
                Text("请选择").tag("")
                ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("income.receiver")
            DatePicker("实际到账时间", selection: $receivedAt, in: ...Date())
                .accessibilityIdentifier("income.receivedAt")
        } header: {
            Text("实收金额")
        } footer: {
            if snapshot.accounts.isEmpty {
                Text("请先返回收入计划添加现金账户。")
            } else if account?.includesInOpening(receivedAt) == true {
                Text("到账时间已在开账范围内，请核对期初金额。").foregroundStyle(FolioTheme.danger)
            } else {
                Text("请在款项实际到账后确认。本期按实收金额入账，之后的计划金额保持不变。")
            }
        }
    }

    private var cancellation: some View {
        let once = income.recurrence == .once
        return Section {
            Button(once ? "取消这笔收入计划" : "跳过或停止重复", role: .destructive) { cancelling = true }
                .accessibilityIdentifier("income.cancel")
                .confirmationDialog("如何处理这期收入？", isPresented: $cancelling, titleVisibility: .visible) {
                    Button(once ? "确认取消计划" : "仅跳过这一次", role: .destructive) { cancel(stop: false) }
                    if !once {
                        Button("从本次起停止重复", role: .destructive) { cancel(stop: true) }
                    }
                    Button("返回", role: .cancel) {}
                } message: {
                    Text("只调整计划，已记录的收入和余额保持不变。")
                }
        }
    }

    private func cancel(stop: Bool) {
        Task {
            do {
                try await session.save { store in
                    try await store.cancelIncome(income, stopRepeating: stop, requestID: request)
                }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
