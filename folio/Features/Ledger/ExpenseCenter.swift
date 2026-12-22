import SwiftUI

struct ExpenseCenter: View {
    @Environment(LedgerSession.self) private var session
    @State private var merging = false

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                let purchases = snapshot.entries.filter { $0.kind == .expense && !$0.isReversed }
                let grouped = Dictionary(grouping: purchases.filter { $0.mergeID != nil }) { $0.mergeID ?? "" }
                let pending = purchases.flatMap { entry in
                    entry.claims.filter { $0.remainingFen > 0 }.map { Pending(entry: entry, claim: $0) }
                }.sorted { ($0.claim.dueOn ?? "9999", $0.id) < ($1.claim.dueOn ?? "9999", $1.id) }
                List {
                    Section {
                        PlanValueLine(
                            "待收合计", amount: snapshot.outstandingClaimsFen.map { Yuan.format($0) } ?? "金额超限",
                            emphasis: true
                        )
                        .accessibilityIdentifier("expenses.outstanding")
                        ForEach([ExpensePartKind.advance, .reimbursement], id: \.rawValue) { kind in
                            let items = pending.filter { $0.claim.kind == kind }
                            if let total = try? items.reduce(Int64(0), { try sumFen($0, $1.claim.remainingFen) }),
                                total > 0
                            {
                                PlanValueLine(kind == .advance ? "代付待收" : "待报销", amount: Yuan.format(total))
                            }
                        }
                    } footer: {
                        Text("按原单记录付款，个人承担的部分计入支出和预算。待收款实际到账后才可用。")
                    }
                    Section {
                        NavigationLink {
                            ExpensePicker()
                        } label: {
                            Label("选择消费拆分或分摊", systemImage: "person.2")
                        }.disabled(purchases.isEmpty)
                        Button("合并多笔消费", systemImage: "rectangle.stack") { merging = true }
                            .disabled(purchases.lazy.filter { $0.mergeID == nil }.prefix(2).count < 2)
                            .accessibilityIdentifier("expenses.merge")
                        if purchases.isEmpty { Text("记一笔支出后，就能拆分、代付或跟踪报销。").foregroundStyle(.secondary) }
                    }
                    if !pending.isEmpty {
                        Section("待收回") {
                            ForEach(pending) { item in
                                NavigationLink {
                                    ExpenseClaimView(expenseID: item.entry.id, partID: item.id)
                                } label: {
                                    ClaimLabel(
                                        claim: item.claim, today: snapshot.plan.window.today, purchase: item.entry.title
                                    )
                                }
                            }
                        }
                    }
                    if !grouped.isEmpty {
                        Section("已合并") {
                            ForEach(grouped.keys.sorted(), id: \.self) { id in
                                if let members = grouped[id], let first = members.first {
                                    NavigationLink {
                                        ExpenseDetail(expenseID: first.id)
                                    } label: {
                                        ExpenseGroupSummary(members: members)
                                    }
                                }
                            }
                        }
                    }
                    let splits = purchases.filter { $0.splitID != nil }
                    if !splits.isEmpty {
                        Section("全部拆分记录") {
                            ForEach(splits) { ExpenseRow(entry: $0) }
                        }
                    }
                }
                .sheet(isPresented: $merging) {
                    AmountVisibilityGate { ExpenseMergeEditor(purchases: purchases.filter { $0.mergeID == nil }) }
                }
            }
        }
        .navigationTitle("拆分与回款")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }

    private struct Pending: Identifiable {
        let entry: LedgerEntry
        let claim: ExpenseClaim
        var id: String { claim.id }
    }
}

struct ClaimLabel: View {
    let claim: ExpenseClaim
    let today: String
    var purchase: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine("\(claim.kind.title) · \(claim.name)", amount: Yuan.format(claim.remainingFen))
            if let purchase { Text(purchase).font(.caption).foregroundStyle(.secondary) }
            let overdue = claim.remainingFen > 0 && (claim.dueOn ?? today) < today
            Text(status).font(.caption).foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
        }
    }

    private var status: String {
        if claim.closedBy != nil { return "已转自担 \(Yuan.format(claim.absorbedFen))" }
        if claim.remainingFen == 0 { return "已结清 · 收回 \(Yuan.format(claim.receivedFen))" }
        let due = claim.dueOn.map { $0 < today ? "已逾期 · \($0)" : "预计 \($0)" }
        return ["已收 \(Yuan.format(claim.receivedFen))", due].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct ExpensePicker: View {
    @Environment(LedgerSession.self) private var session
    @State private var query = ""
    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                let matches = snapshot.entries.filter {
                    $0.kind == .expense && !$0.isReversed && $0.matchesLedgerSearch(query)
                }
                List(matches) { ExpenseRow(entry: $0) }
                    .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
                    .searchable(text: $query, prompt: "搜索商户、备注或分类")
            }
        }
        .navigationTitle("选择消费")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ExpenseRow: View {
    let entry: LedgerEntry
    var body: some View {
        NavigationLink {
            ExpenseDetail(expenseID: entry.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                PlanValueLine(entry.title, amount: Yuan.format(entry.expenseFen))
                Text("\(entry.businessDay) · \(entry.accountName) · 原付款 \(Yuan.format(entry.amountFen))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ExpenseGroupSummary: View {
    let members: [LedgerEntry]
    var body: some View {
        let paid = try? members.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
        let cost = try? members.reduce(Int64(0)) { try sumFen($0, $1.expenseFen) }
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine(
                members.first?.mergeName ?? "合并消费", amount: cost.map { Yuan.format($0) } ?? "金额超限", emphasis: true)
            Text("\(members.count) 笔 · 原付款 \(paid.map { Yuan.format($0) } ?? "金额超限") · 上方为个人支出")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ExpenseMergeEditor: View {
    let purchases: [LedgerEntry]
    @State private var name = ""
    @State private var query = ""
    @State private var selected = Set<String>()
    @State private var request = UUID()

    var body: some View {
        let chosen = purchases.filter { selected.contains($0.id) }
        let total = try? chosen.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
        let valid = (2...100).contains(chosen.count) && cleaned(name) != nil && total != nil
        LedgerForm(title: "合并消费", canSave: valid, saveTitle: "合并") {
            Section {
                TextField("名称，如周末出游", text: $name)
                PlanValueLine("已选 \(chosen.count) 笔", amount: total.map { Yuan.format($0) } ?? "金额超限")
            } footer: {
                Text("选择 2 至 100 笔付款一起查看。保留每笔的日期、账户和凭证，各期预算与余额保持不变。")
            }
            Section {
                TextField("搜索商户、备注或分类", text: $query)
                ForEach(purchases.filter { $0.matchesLedgerSearch(query) }) { entry in
                    let checked = selected.contains(entry.id)
                    Button {
                        if checked { selected.remove(entry.id) } else { selected.insert(entry.id) }
                    } label: {
                        HStack {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                PlanValueLine(entry.title, amount: Yuan.format(entry.amountFen))
                                Text("\(entry.businessDay) · \(entry.accountName)").font(.caption).foregroundStyle(
                                    .secondary)
                            }
                        }
                    }
                    .disabled(!checked && selected.count >= 100)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                }
            }
        } save: { store in
            try await store.mergeExpenses(chosen, name: name, requestID: request)
        }
    }
}
