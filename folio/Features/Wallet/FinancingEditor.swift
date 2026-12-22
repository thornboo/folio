import SwiftUI

struct FinancingEditor: View {
    private struct Source: Identifiable {
        let id: String
        let name: String
        let day: String
        let amount: Int64
    }

    private enum Reserve: String, CaseIterable {
        case current = "本期应还"
        case next = "最近几期"
        case principal = "全部剩余本金"
    }

    let snapshot: LedgerSnapshot
    private let fixedCard: String?
    private let statementID: String?
    @State private var kind: FinancingKind
    @State private var cardID: String
    @State private var cashID: String
    @State private var sourceID = ""
    @State private var name = ""
    @State private var principal = ""
    @State private var count: String
    @State private var interest = ""
    @State private var fee = ""
    @State private var started = Date()
    @State private var firstDue = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    @State private var undated = false
    @State private var reserve = Reserve.current
    @State private var periodsAhead = 1
    @State private var request = UUID()

    init(snapshot: LedgerSnapshot, cardID: String?, statementID: String?) {
        self.snapshot = snapshot
        self.fixedCard = cardID
        self.statementID = statementID
        let cards = snapshot.creditAccounts
        let card = cardID == nil && cards.count == 1 ? cards.first : cards.first { $0.id == cardID }
        let kind: FinancingKind =
            cardID == nil ? .consumer : (statementID != nil || card?.unbilled.isEmpty == true ? .statement : .purchase)
        _kind = State(initialValue: kind)
        _cardID = State(initialValue: card?.id ?? "")
        let payer = kind.isCredit ? card?.payFromID : nil
        _cashID = State(initialValue: payer ?? (snapshot.accounts.count == 1 ? snapshot.accounts[0].id : ""))
        _count = State(initialValue: kind.isCredit ? "3" : "1")
    }

    private var card: CreditAccount? { snapshot.creditAccounts.first { $0.id == cardID } }
    private var personal: Bool { kind == .borrow || kind == .lend }
    private var noDate: Bool { personal && Int(count) == 1 && undated }
    private var kinds: [FinancingKind] {
        FinancingKind.allCases.filter {
            fixedCard != nil ? $0.isCredit : !$0.isCredit || !snapshot.creditAccounts.isEmpty
        }
    }

    private var sources: [Source] {
        guard kind.isCredit, let card else { return [] }
        if kind == .statement {
            return card.statements.compactMap { bill in
                guard bill.financedFen == 0, bill.remainingFen >= 2 else { return nil }
                return Source(
                    id: bill.id, name: "\(card.name)账单", day: bill.closesOn, amount: bill.remainingFen)
            }
        }
        let entries = snapshot.entries.filter {
            $0.kind == .expense && !$0.isReversed && !$0.historical && $0.draft.accountID == card.id
                && $0.financedPlanID == nil
        }
        let names = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.title) })
        return card.unbilled.reversed().compactMap { item in
            guard !item.isOpening, item.financedFen == 0, item.remainingFen >= 2, let name = names[item.id]
            else { return nil }
            return Source(id: item.id, name: name, day: item.businessDay, amount: item.remainingFen)
        }
    }

    private var policy: SpendingPlan.ReservePolicy {
        if kind.isReceivable { return .currentPeriod }
        if noDate { return .fullPrincipal }
        switch reserve {
        case .current: return .currentPeriod
        case .next: return .nextPeriods(periodsAhead)
        case .principal: return .fullPrincipal
        }
    }

    private func terms(for source: Source?) -> FinancingTerms? {
        guard let amount = kind.isCredit ? source?.amount : Yuan.parse(principal),
            let count = Int(count), ((kind.isCredit ? 2 : 1)...360).contains(count), amount >= Int64(count),
            let interest = interest.isEmpty ? 0 : Yuan.parse(interest),
            let fee = fee.isEmpty ? 0 : Yuan.parse(fee)
        else { return nil }
        return FinancingTerms(
            principalFen: amount, count: count, firstDueOn: noDate ? nil : BusinessDay.local(firstDue),
            interestFen: interest, feeFen: fee, policy: policy)
    }

    var body: some View {
        let list = sources
        let selected = statementID ?? sourceID
        let source = selected.isEmpty && list.count == 1 ? list.first : list.first { $0.id == selected }
        let contractName = cleaned(name) ?? source.map { kind == .statement ? "\($0.name) · \($0.day)" : $0.name }
        let terms = terms(for: source)
        let preview = try? terms?.schedule()
        let beforeSource = BusinessDay.local(started) < (source?.day ?? "")
        let valid = contractName != nil && !cashID.isEmpty && preview != nil && !beforeSource
        LedgerForm(title: fixedCard == nil ? "新增分期或借贷" : "登记分期", canSave: valid, saveTitle: "确认登记") {
            Section {
                if statementID == nil {
                    Picker("类型", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("financing.kind")
                } else {
                    LabeledContent("类型", value: kind.title)
                }
                if kind.isCredit {
                    creditSource(list, source: source)
                }
                TextField(personal ? "对方姓名" : (kind.isCredit ? "分期名称（选填）" : "贷款名称或用途"), text: $name)
                    .accessibilityIdentifier("financing.name")
                if !kind.isCredit {
                    AmountInput(text: $principal, id: "financing.principal")
                }
                Picker(kind.isCredit ? "还款账户" : (kind.isReceivable ? "转出账户" : "到账账户"), selection: $cashID) {
                    Text("请选择").tag("")
                    ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
                }.accessibilityIdentifier("financing.cash")
                DatePicker("开始时间", selection: $started, in: ...Date())
                    .accessibilityIdentifier("financing.start")
            } footer: {
                if beforeSource {
                    Text("开始时间不能早于原消费或账单日期。").foregroundStyle(FolioTheme.danger)
                }
                if kind.isCredit {
                    Text("将剩余本金全部转入分期，原消费只计一次，信用额度仍被占用。")
                } else if kind.isReceivable {
                    Text("本金会从转出账户扣除，收回前不计入可用现金。")
                } else {
                    Text("借入本金增加现金和负债，不计收入。默认从到账账户还款。")
                }
            }
            datesAndCharges
            if !kind.isReceivable && !noDate {
                reserves
            }
            if let preview, let terms {
                Section("每期明细") {
                    let total = terms.principalFen + terms.interestFen + terms.feeFen
                    PlanValueLine(kind.isReceivable ? "合计应收" : "合计应还", amount: Yuan.format(total), emphasis: true)
                    ForEach(preview) { period in
                        FinancingPeriodRow(period: period)
                    }
                }
            } else if terms != nil || source != nil || !principal.isEmpty {
                Text("请核对本金、期数、首期日期和本息费用。").font(.footnote).foregroundStyle(FolioTheme.danger)
            }
        } save: { store in
            guard let terms, let contractName else { throw LedgerError.invalidAmount }
            let draft = FinancingDraft(
                kind: kind, name: contractName, cashAccountID: cashID, terms: terms, sourceID: source?.id)
            _ = try await store.createFinancing(draft, requestID: request, date: started)
        }
        .onChange(of: kind) {
            count = kind.isCredit ? "3" : "1"
            name = ""
            sourceID = ""
            undated = false
            let payer = kind.isCredit ? card?.payFromID : nil
            cashID = payer ?? (snapshot.accounts.count == 1 ? snapshot.accounts[0].id : "")
        }
        .onChange(of: cardID) {
            sourceID = ""
            cashID = card?.payFromID ?? (snapshot.accounts.count == 1 ? snapshot.accounts[0].id : "")
        }
        .onChange(of: started) { if firstDue < started { firstDue = started } }
        .onChange(of: count) { periodsAhead = min(periodsAhead, max(1, Int(count) ?? 1)) }
        .privacySensitive()
    }

    @ViewBuilder private func creditSource(_ list: [Source], source: Source?) -> some View {
        if fixedCard == nil {
            Picker("信用账户", selection: $cardID) {
                Text("请选择").tag("")
                ForEach(snapshot.creditAccounts) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("financing.card")
        } else if let card {
            LabeledContent("信用账户", value: card.name)
        }
        if card != nil {
            if list.count > 1 && statementID == nil {
                Picker(kind == .purchase ? "未出账消费" : "已出账账单", selection: $sourceID) {
                    Text("请选择").tag("")
                    ForEach(list) { item in
                        Text("\(item.name) · \(item.day) · \(Yuan.format(item.amount))").tag(item.id)
                    }
                }.pickerStyle(.navigationLink).accessibilityIdentifier("financing.source")
            } else if let source {
                LabeledContent(source.name, value: source.day)
            } else {
                Text(kind == .purchase ? "暂无可转分期的未出账消费。" : "暂无可转分期的已出账账单。")
                    .foregroundStyle(FolioTheme.secondaryText)
            }
            if let source {
                PlanValueLine("转分期本金", amount: Yuan.format(source.amount), emphasis: true)
            }
        }
    }

    private var datesAndCharges: some View {
        Section {
            LabeledContent("总期数") {
                TextField("期数", text: $count).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("financing.count")
            }
            if personal && Int(count) == 1 {
                Toggle("暂未约定日期", isOn: $undated).accessibilityIdentifier("financing.undated")
            }
            if !noDate {
                DatePicker(
                    kind.isReceivable ? "首期收款日" : "首期还款日", selection: $firstDue,
                    in: Calendar.current.startOfDay(for: started)..., displayedComponents: .date
                ).accessibilityIdentifier("financing.firstDue")
            }
            FinancingAmountField(title: "总利息", value: $interest, id: "financing.interest")
            FinancingAmountField(title: "总费用", value: $fee, id: "financing.fee")
        } header: {
            Text("合同约定")
        } footer: {
            if noDate && !kind.isReceivable {
                Text("未约定日期的借入款将全额预留。")
            }
            Text("可分 \(kind.isCredit ? 2 : 1) 至 360 期，每期本金至少 0.01 元。总利息、总费用可留空，按月均摊，余数计入末期。")
        }
    }

    private var reserves: some View {
        Section {
            Picker("还款预留", selection: $reserve) {
                ForEach(Reserve.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.accessibilityIdentifier("financing.reserve")
            if reserve == .next {
                Stepper("最近 \(periodsAhead) 期", value: $periodsAhead, in: 1...min(360, max(1, Int(count) ?? 1)))
                    .accessibilityIdentifier("financing.reserveCount")
            }
        } footer: {
            Text("本期和逾期应还始终包含在预留中，最近几期从首笔未结清的款项算起。")
        }
    }
}

struct FinancingAmountField: View {
    let title: String
    @Binding var value: String
    let id: String

    var body: some View {
        LabeledContent(title) {
            TextField("0.00", text: $value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .monospacedDigit().accessibilityLabel(title).accessibilityIdentifier(id)
            Text("元").foregroundStyle(FolioTheme.secondaryText)
        }
        if !value.isEmpty && Yuan.parse(value) == nil {
            Text("请输入有效金额，最多两位小数。").font(.footnote).foregroundStyle(FolioTheme.danger)
        }
    }
}
