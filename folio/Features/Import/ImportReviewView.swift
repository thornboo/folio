import SwiftUI

struct ImportReviewView: View {
    private enum Action: Hashable {
        case match
        case post(EntryKind)
        var title: String {
            switch self {
            case .match: "关联已有账单"
            case .post(.refund): "退回原消费"
            case .post(.repayment): "核销还款"
            case .post(let kind): "记为" + kind.title
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    let event: ImportEvidence
    let snapshot: LedgerSnapshot
    private let matches: [LedgerEntry]
    private let originals: [LedgerEntry]
    private let actions: [Action]
    private let payables: [(CreditAccount, CreditStatement, Int64)]
    @State private var action: Action
    @State private var account: String
    @State private var category: String
    @State private var target = ""
    @State private var bill = ""
    @State private var fundChoice: String?
    @State private var request = UUID()
    @State private var ignoring = false
    @State private var checkingLeg: LedgerEntry?
    @State private var separateTransfer = false
    @State private var issue: String?

    init(event: ImportEvidence, snapshot: LedgerSnapshot) {
        self.event = event
        self.snapshot = snapshot
        let cashIDs = Set(snapshot.accounts.map(\.id))
        let matches = snapshot.entries.filter {
            event.canMatch($0, supportedBy: snapshot.imports.linked[$0.id] ?? [])
        }.sorted {
            abs($0.occurredAt.timeIntervalSince(event.line.date))
                < abs($1.occurredAt.timeIntervalSince(event.line.date))
        }
        self.matches = matches
        let refundable = cashIDs.union(snapshot.creditAccounts.map(\.id))
        originals = snapshot.entries.filter { refundable.contains($0.draft.accountID) && event.canRefund($0) }
        payables = snapshot.creditAccounts.flatMap { card in
            card.statements.compactMap { statement -> (CreditAccount, CreditStatement, Int64)? in
                let line = event.line
                guard statement.closesOn <= line.day,
                    !card.includesInOpening(day: line.day, seconds: line.seconds),
                    let available = try? card.payable(
                        statement, on: line.day, through: line.dateOnly ? .max : line.seconds
                    ).total(\.remainingFen),
                    available >= line.amountFen
                else { return nil }
                return (card, statement, available)
            }
        }
        var available: [Action] = []
        if event.acceptedVersionFen == nil {
            if !matches.isEmpty { available.append(.match) }
            if !event.hasActiveEntry, event.line.kind == .refund && event.line.direction != .outgoing {
                available.append(.post(.refund))
            } else if !event.hasActiveEntry, event.noticeTargetID == nil, event.line.kind == .repayment {
                available.append(.post(.repayment))
            } else if event.canRecord {
                if event.line.kind == .transfer { available.append(.post(.transfer)) }
                if event.line.direction != .incoming { available.append(.post(.expense)) }
                if event.line.direction != .outgoing { available.append(.post(.income)) }
                if event.line.kind != .transfer, cashIDs.count >= 2 { available.append(.post(.transfer)) }
                if event.line.direction != .incoming, !payables.isEmpty { available.append(.post(.repayment)) }
            }
        }
        actions = available
        let initial = available.first ?? .match
        _action = State(initialValue: initial)
        let suggested = event.accountID ?? ""
        let valid =
            cashIDs.contains(suggested)
            || (initial == .post(.expense) && snapshot.creditAccounts.contains { $0.id == suggested })
        _account = State(
            initialValue: valid && !(initial == .post(.transfer) && event.line.direction == .incoming) ? suggested : "")
        _category = State(initialValue: event.line.category ?? "")
    }

    private var currentCash: LedgerAccount? { snapshot.accounts.first { $0.id == account } }
    private var historical: Bool {
        currentCash?.includesInOpening(day: event.line.day, seconds: event.line.seconds) == true
    }
    private var selectedExpense: LedgerEntry? { originals.first { $0.id == target } }
    private var conflictingReturn: LedgerEntry? {
        guard let selectedExpense else { return nil }
        return event.potentialReturn(for: selectedExpense, in: snapshot.entries, linked: snapshot.imports.linked)
    }

    private var bankLegs: [LedgerEntry] {
        guard action == .post(.transfer) else { return [] }
        return event.potentialTransferLegs(
            from: account, to: target, in: snapshot.entries, linked: snapshot.imports.linked)
    }

    private var eligibleFunds: [FundItem] {
        let accountID: String
        let kind: EntryKind
        let day: String
        switch action {
        case .match:
            guard let entry = matches.first(where: { $0.id == target }), !entry.historical, !entry.settlesFund else {
                return []
            }
            (accountID, kind, day) = (entry.draft.accountID, entry.kind, entry.businessDay)
        case .post(let type):
            guard !historical, type == .expense || type == .income else { return [] }
            (accountID, kind, day) = (account, type, event.line.day)
        }
        return snapshot.fundItems.filter {
            $0.kind != .refund && $0.kind.entryKind == kind && $0.accountID == accountID && $0.isOpen
                && $0.businessDay <= day && $0.accepts(event.line.amountFen)
                && (bill.isEmpty || $0.billID == nil)
        }
    }

    private func likelyMatch(_ fund: FundItem) -> Bool {
        if let hash = fund.orderHash, fund.provider == event.source { return hash == event.line.externalID }
        return fund.merchant == event.line.merchant || fund.amountFen == event.line.amountFen
    }

    @ViewBuilder private var fundPicker: some View {
        let funds = eligibleFunds
        if !funds.isEmpty {
            let required = funds.contains(where: likelyMatch)
            Picker("核销资金跟踪", selection: $fundChoice) {
                Text(required ? "请核对" : "未选择").tag(String?.none)
                Text("另一笔交易，保留跟踪").tag(Optional(""))
                ForEach(funds) { fund in
                    Text("\(fund.merchant) · \(fund.kind.title) · \(Yuan.format(fund.amountFen)) · \(fund.businessDay)")
                        .tag(Optional(fund.id))
                }
            }.accessibilityIdentifier("review.fund")
            if let fund = funds.first(where: { $0.id == fundChoice }) {
                if fund.kind == .deposit {
                    note("只将本笔金额计为扣款，剩余押金 \(Yuan.format(fund.amountFen - event.line.amountFen)) 退回原账户。")
                } else {
                    note("结清这笔跟踪，同一笔资金只计算一次。")
                }
            } else if required && fundChoice == nil {
                note("该账户有相近的待处理记录，请核对是否为同一笔。")
            }
        }
    }

    private var resolution: ImportResolution? {
        guard actions.contains(action) else { return nil }
        let funds = eligibleFunds
        guard fundChoice != nil || !funds.contains(where: likelyMatch) else { return nil }
        let selectedFund = funds.first { $0.id == fundChoice }?.id
        if action != .match && event.line.date > Date() { return nil }
        switch action {
        case .match:
            return matches.contains { $0.id == target } ? .match(target, fundID: selectedFund) : nil
        case .post(.transfer):
            guard currentCash != nil, !historical, account != target,
                separateTransfer || bankLegs.isEmpty,
                snapshot.accounts.contains(where: {
                    $0.id == target && !$0.includesInOpening(day: event.line.day, seconds: event.line.seconds)
                })
            else { return nil }
            return .transfer(from: account, to: target)
        case .post(.repayment):
            guard currentCash != nil, !historical, payables.contains(where: { $0.1.id == target }) else { return nil }
            return .repay(from: account, statement: target)
        case .post(.refund):
            guard selectedExpense != nil, conflictingReturn == nil else { return nil }
            return .refund(expense: target)
        case .post(let kind):
            let card = snapshot.creditAccounts.first { $0.id == account }
            guard
                currentCash != nil
                    || (kind == .expense
                        && card?.includesInOpening(day: event.line.day, seconds: event.line.seconds) == false)
            else { return nil }
            let linked = snapshot.plan.bills.first { $0.id == bill }
            return .record(
                kind, account: account, category: cleaned(category), bill: linked, historical: historical,
                fundID: selectedFund)
        }
    }

    var body: some View {
        LedgerForm(title: "核对流水", canSave: resolution != nil, saveTitle: "确认") {
            Section {
                VStack(spacing: 7) {
                    Text(event.line.merchant).font(.headline)
                    Text(Yuan.format(event.line.amountFen))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .minimumScaleFactor(0.55).lineLimit(1).monospacedDigit()
                    Text(event.line.timeLabel).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 4)
            }.listRowBackground(Color.clear)
            Section {
                LabeledContent("账单来源", value: event.source.name + " · " + event.line.method)
                LabeledContent("原始方向", value: event.line.flowTitle)
                if let reason = event.reason {
                    Label(reason.title, systemImage: "info.circle").foregroundStyle(.secondary)
                }
                if let id = event.noticeTargetID, let entry = snapshot.entries.first(where: { $0.id == id }) {
                    LabeledContent("账本已有支出", value: Yuan.format(entry.amountFen))
                    Text("相同订单已有记录。请核对实际扣款，避免重复记账。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let accepted = event.acceptedVersionFen {
                Section {
                    Text("同一流水号已有一笔 \(Yuan.format(accepted)) 的有效记录。请先核对原账单。如需采用本条，请先撤销原记录。")
                }
            } else if event.noticeTargetID != nil && actions.isEmpty {
                Section { Text("正式流水与已有记录不一致。请先核对原交易，确认有误后再撤销原入账或忽略这条流水。") }
            } else if event.hasActiveEntry && actions.isEmpty {
                Section { Text("原账单仍然有效。请先核对或撤销账单，再重新处理。") }
            } else if actions.isEmpty {
                Section { Text("退款方向为支出，无法作为到账处理。请核实原始流水。") }
            } else {
                Section {
                    if actions.count > 1 {
                        Picker("处理方式", selection: $action) {
                            ForEach(actions, id: \.self) { Text($0.title).tag($0) }
                        }.accessibilityIdentifier("review.action")
                            .onChange(of: action) {
                                target = ""
                                bill = ""
                                fundChoice = nil
                                category =
                                    event.line.kind.ordinary.map {
                                        action == .post($0) ? (event.line.category ?? "") : ""
                                    } ?? ""
                                if action != .post(.expense), currentCash == nil { account = "" }
                                if action == .post(.transfer), event.line.direction == .incoming { account = "" }
                            }
                    } else {
                        Text(action.title).fontWeight(.medium)
                    }
                    fields
                    fundPicker
                } footer: {
                    if event.line.date > Date() {
                        Text("流水时间在未来，请核对交易时间后再处理。")
                    } else if event.reason == .conflict {
                        Text("请选择核实过的版本。同一流水号只能有一条有效记录。")
                    }
                }
            }
            Section {
                Button("忽略这条流水", role: .destructive) { ignoring = true }
                    .accessibilityIdentifier("review.ignore")
                    .confirmationDialog("忽略这条流水？", isPresented: $ignoring, titleVisibility: .visible) {
                        Button("确认忽略", role: .destructive) { ignore() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("余额和收支保持不变。再次导入同一流水时将跳过。")
                    }
                    .alert("未能忽略", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                        Button("好", role: .cancel) {}
                    } message: {
                        Text(issue ?? "")
                    }
            }
        } save: { store in
            guard let resolution else { throw ImportError.invalidChoice }
            try await store.resolveImport(event, as: resolution, requestID: request)
        }
        .onChange(of: account) {
            separateTransfer = false
            fundChoice = nil
        }
        .onChange(of: target) {
            separateTransfer = false
            fundChoice = nil
        }
        .sheet(item: $checkingLeg) { entry in
            AmountVisibilityGate {
                EntryDetail(
                    entry: entry, hidden: false, sources: snapshot.imports.linked[entry.id] ?? [],
                    snapshot: snapshot, onOpenSavings: nil)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        switch action {
        case .match:
            if event.hasActiveEntry { note("原账单仍然有效。可以重新关联，或在原账单详情中撤销后再记。") }
            entryPicker("已有账单", matches)
            note("关联来源后保留原账单的账户、分类和金额。")
        case .post(.refund):
            if originals.isEmpty {
                note("没有找到可退款的原消费。请核对退款账户、原消费时间和剩余可退金额。")
            } else {
                entryPicker("原消费", originals)
                if let selectedExpense {
                    if let other = conflictingReturn {
                        note("已有相近的同额\(other.kind.title)「\(other.title)」。请先核对，若误记成收入请先撤销，已记为退款可直接关联。")
                    } else if snapshot.creditAccounts.contains(where: { $0.id == selectedExpense.draft.accountID }) {
                        note("退回「\(selectedExpense.accountName)」，冲减原消费和同账户欠款。多退的部分留在原账户，不增加可用现金。")
                    } else {
                        note("退回「\(selectedExpense.accountName)」，冲减原消费日的支出，不计入收入。")
                    }
                }
            }
        case .post(.repayment):
            if payables.isEmpty {
                note("没有符合日期和剩余金额的信用账单。请在信用账户核对出账情况后再来处理。")
            } else {
                accountPicker("还款账户")
                Picker("信用账单", selection: $target) {
                    Text("请选择").tag("")
                    ForEach(payables, id: \.1.id) { card, statement, available in
                        Text("\(card.name) · \(statement.closesOn) · 当时应还 \(Yuan.format(available))").tag(
                            statement.id)
                    }
                }.accessibilityIdentifier("review.statement")
                note("只登记已完成的还款，减少现金和欠款，不再计入支出。")
            }
        case .post(.transfer):
            if snapshot.accounts.count < 2 {
                note("账户之间转账需要两个现金账户。若这笔钱付给了他人，可以改选支出。")
            } else {
                accountPicker("转出账户")
                Picker("转入账户", selection: $target) {
                    Text("请选择").tag("")
                    ForEach(snapshot.accounts.filter { $0.id != account }) { Text($0.name).tag($0.id) }
                }.accessibilityIdentifier("review.destination")
                if bankLegs.isEmpty {
                    note("仅调整账户余额，不计入收支。")
                } else {
                    Label("另一张卡有同日同额的收支", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.warning)
                        .accessibilityIdentifier("review.transferWarning")
                    ForEach(bankLegs) { entry in
                        Button {
                            checkingLeg = entry
                        } label: {
                            LabeledContent(entry.accountName + " · " + entry.kind.title, value: entry.title)
                        }
                        .accessibilityIdentifier("review.bankLeg")
                    }
                    note("若是同一笔，请点开并撤销误记的收支。确认转账后，把待确认的另一侧关联到这笔转账。")
                    Toggle("已核对，这是另一笔转账", isOn: $separateTransfer)
                        .accessibilityIdentifier("review.separateTransfer")
                }
            }
        case .post(let kind):
            accountPicker(kind == .expense ? "付款账户" : "收款账户", includeCredit: kind == .expense)
            Picker("分类", selection: $category) {
                Text("未分类").tag("")
                ForEach(kind.categories, id: \.self) { Text($0).tag($0) }
            }.accessibilityIdentifier("review.category")
            if historical {
                note("流水已包含在期初余额中，本次仅补历史收支，当前现金余额不变。")
            } else if let card = snapshot.creditAccounts.first(where: { $0.id == account }),
                card.includesInOpening(day: event.line.day, seconds: event.line.seconds)
            {
                note("交易在信用账户开账时或之前，请核对期初欠款。")
            } else if kind == .expense {
                let bills = snapshot.plan.bills.filter { $0.amountFen == event.line.amountFen }
                if !bills.isEmpty {
                    Picker("关联待付", selection: $bill) {
                        Text("不关联").tag("")
                        ForEach(bills) { Text($0.name + " · " + $0.dueOn).tag($0.id) }
                    }.accessibilityIdentifier("review.bill")
                    note("关联后同步结清该笔待付，避免重复预留。")
                }
            }
        }
    }

    private func entryPicker(_ title: String, _ entries: [LedgerEntry]) -> some View {
        Picker(title, selection: $target) {
            Text("请选择").tag("")
            ForEach(entries) { entry in
                Text("\(entry.title) · \(entry.subtitle) · \(Yuan.format(entry.amountFen)) · \(entry.localTimeLabel)")
                    .tag(entry.id)
            }
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("review.entry")
    }

    private func accountPicker(_ title: String, includeCredit: Bool = false) -> some View {
        Picker(title, selection: $account) {
            Text("请选择").tag("")
            ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
            if includeCredit {
                ForEach(snapshot.creditAccounts) { Text($0.name).tag($0.id) }
            }
        }.accessibilityIdentifier("review.account")
            .onChange(of: account) {
                bill = ""
                if target == account { target = "" }
            }
    }

    private func note(_ message: String) -> some View {
        Text(message).font(.footnote).foregroundStyle(.secondary)
    }

    private func ignore() {
        Task {
            do {
                try await session.save { try await $0.resolveImport(event, as: .ignore, requestID: request) }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
