import SwiftUI

struct BudgetLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool

    var body: some View {
        NavigationLink(value: LedgerDestination.budgets) {
            FolioLedgerLine(symbol: "chart.pie", tint: FolioTheme.accent, disclosure: true) {
                Text("预算管理").font(FolioFont.headline)
                Text("查看消费进度和本期调整建议").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                if !hidden && !snapshot.budgets.isEmpty {
                    Text("\(snapshot.budgets.count) 项").font(FolioFont.detail)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan.budgets")
    }
}

private struct BudgetSeed: Identifiable {
    let id = UUID()
    var draft: BudgetDraft?
}

struct BudgetCenter: View {
    @Environment(LedgerSession.self) private var session
    @State private var seed: BudgetSeed?

    var body: some View {
        if case .ready(let snapshot) = session.state {
            let review = session.currentAnalysis?.budgetReview ?? (try? BudgetReview(snapshot: snapshot))
            List {
                Section {
                    Button("新增预算", systemImage: "plus") { seed = .init() }
                        .accessibilityIdentifier("budget.add")
                } footer: {
                    Text("预算只跟踪消费，不预留资金。相同支出可以同时计入总预算、分类和项目，各项金额不相加。")
                }
                if let review {
                    rows("本期预算", review.active)
                    if !review.adjustments.isEmpty {
                        Section {
                            ForEach(review.adjustments) { change in
                                NavigationLink {
                                    AmountVisibilityGate { BudgetDetail(id: change.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        PlanValueLine(
                                            change.title,
                                            amount:
                                                "\(Yuan.format(change.currentFen)) → \(Yuan.format(change.proposedFen))"
                                        )
                                        Text(change.reason).font(.footnote).foregroundStyle(FolioTheme.secondaryText)
                                    }
                                }
                            }
                        } header: {
                            Text("AI 本期调整建议")
                        } footer: {
                            Text("本机根据已到账收入、待付和资金缺口计算。进入详情确认后才生效。")
                        }
                    }
                    if !review.suggestions.isEmpty {
                        Section {
                            ForEach(review.suggestions) { suggestion in
                                Button {
                                    seed = .init(draft: suggestion.draft)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        PlanValueLine(suggestion.title, amount: Yuan.format(suggestion.amountFen))
                                        Text(suggestion.reason).font(.footnote).foregroundStyle(
                                            FolioTheme.secondaryText)
                                    }
                                }
                            }
                        } header: {
                            Text("建议新增的预算")
                        } footer: {
                            Text("点选建议后可以修改额度。建议反映过往消费习惯，实际可支配金额以首页为准。")
                        }
                    } else if review.items.isEmpty {
                        Text("先设置一个月度总预算，或从常用分类开始。积累足够消费记录后，这里会显示额度建议。")
                            .foregroundStyle(FolioTheme.secondaryText)
                    }
                    rows("尚未开始", review.items.filter { $0.status == .upcoming })
                    rows("已结束", review.items.filter { $0.status == .ended })
                } else {
                    Text(BudgetError.unavailable.localizedDescription)
                }
            }
            .privacySensitive()
            .navigationTitle("预算管理")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $seed) { seed in
                AmountVisibilityGate {
                    BudgetEditor(snapshot: snapshot, draft: seed.draft, history: review?.history)
                }
            }
        }
    }

    @ViewBuilder private func rows(_ title: String, _ items: [BudgetProgress]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    NavigationLink {
                        AmountVisibilityGate { BudgetDetail(id: item.id) }
                    } label: {
                        BudgetMeter(item: item)
                    }
                }
            }
        }
    }
}

private struct BudgetMeter: View {
    let item: BudgetProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(item.title).font(FolioFont.headline)
            Text("\(item.period.start) 至 \(item.period.end)").font(.footnote).foregroundStyle(FolioTheme.secondaryText)
            PlanValueLine("已用 \(Yuan.format(item.spentFen))", amount: "额度 \(Yuan.format(item.limitFen))")
            FolioProgressBar(
                fraction: item.fraction, tint: item.warningText == nil ? FolioTheme.accent : FolioTheme.warning,
                height: 6)
            if let warning = item.warningText {
                Text(warning).font(.footnote).foregroundStyle(
                    item.status == .over ? FolioTheme.danger : FolioTheme.warning)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct BudgetDetail: View {
    let id: String
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @AppStorage("smallExpenseLimitFen") private var smallLimit = SmallSpending.defaultLimit
    @State private var editing: BudgetModification?
    @State private var selected: LedgerEntry?

    var body: some View {
        if case .ready(let snapshot) = session.state {
            let review = session.currentAnalysis?.budgetReview ?? (try? BudgetReview(snapshot: snapshot))
            if let item = review?.items.first(where: { $0.id == id }) {
                List {
                    Section {
                        BudgetMeter(item: item)
                        PlanValueLine(
                            item.remainingFen < 0 ? "超出" : "剩余", amount: Yuan.format(abs(item.remainingFen)),
                            emphasis: true)
                        if item.isActive {
                            PlanValueLine("剩余日均（含今天）", amount: Yuan.format(item.dailyFen))
                        }
                    } footer: {
                        Text("按退款后个人承担的金额统计。拆分消费只计入符合本预算的部分，同一笔消费只列一次。日均可支配金额请看首页。")
                    }
                    if let change = review?.adjustments.first(where: { $0.id == id }) {
                        Section("AI 本期调整建议") {
                            PlanValueLine("建议额度", amount: Yuan.format(change.proposedFen))
                            Text(change.reason).font(.footnote)
                            Button("核对调整建议") { editing = .init(item: item, action: .accept(change)) }
                                .accessibilityIdentifier("budget.review")
                        }
                    }
                    Section {
                        if item.budget.temporaryFen != nil {
                            PlanValueLine("常规额度", amount: Yuan.format(item.budget.standardFen))
                            Button("恢复常规额度") { editing = .init(item: item, action: .restore) }
                        }
                        if item.status != .ended {
                            Button("修改额度") { editing = .init(item: item, action: .edit) }
                        }
                        Button("归档预算", role: .destructive) { editing = .init(item: item, action: .archive) }
                    }
                    if !item.entries.isEmpty {
                        let small = item.entries.filter { SmallSpending.includes($0, limitFen: Int64(smallLimit)) }
                        Section("计入预算的消费 · \(item.entries.count) 笔") {
                            if !small.isEmpty {
                                let subtotal = small.reduce(Int64(0)) { $0 + item.scope.amount(in: $1) }
                                PlanValueLine("其中小额 \(small.count) 笔", amount: Yuan.format(subtotal))
                            }
                            ForEach(item.entries) { entry in
                                Button {
                                    selected = entry
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        let category = entry.expenseParts.isEmpty ? entry.reportingCategory : "拆分消费"
                                        PlanValueLine(
                                            entry.merchantName ?? item.scope.category?.path ?? category ?? "支出",
                                            amount: Yuan.format(item.scope.amount(in: entry)))
                                        Text("\(entry.businessDay) · \(entry.accountName)").font(.caption)
                                            .foregroundStyle(FolioTheme.secondaryText)
                                    }
                                }
                            }
                        }
                    }
                }
                .privacySensitive()
                .navigationTitle("预算详情")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(item: $editing) { modification in
                    AmountVisibilityGate { BudgetEditForm(modification: modification) }
                }
                .sheet(item: $selected) { selected in
                    if let entry = snapshot.entries.first(where: { $0.id == selected.id }) {
                        AmountVisibilityGate {
                            EntryDetail(
                                entry: entry, hidden: false, sources: snapshot.imports.linked[entry.id] ?? [],
                                snapshot: snapshot, onOpenSavings: nil)
                        }
                    }
                }
            } else if !snapshot.budgets.contains(where: { $0.id == id }) {
                Color.clear.onAppear { dismiss() }
            } else {
                Text(BudgetError.unavailable.localizedDescription)
            }
        }
    }
}
