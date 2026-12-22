import SwiftUI

/// Keep the original payment visible above the allocation and its receipts.
struct ExpenseDetailLink: View {
    let entry: LedgerEntry
    let snapshot: LedgerSnapshot
    var body: some View {
        if entry.kind == .expense {
            NavigationLink {
                ExpenseDetail(expenseID: entry.id)
            } label: {
                FolioCard {
                    HStack {
                        Label(entry.mergeName ?? "拆分、代付与报销", systemImage: "person.2")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                }
            }.accessibilityIdentifier("detail.expenses")
        } else if let id = entry.recoveryID,
            let original = snapshot.entries.first(where: { entry in
                entry.expenseParts.contains { $0.recoveries.contains { $0.id == id } }
            }), let claim = original.claims.first(where: { $0.recoveries.contains { $0.id == id } })
        {
            NavigationLink {
                ExpenseClaimView(expenseID: original.id, partID: claim.id)
            } label: {
                FolioCard {
                    HStack {
                        Label("查看\(claim.kind.title) · \(claim.name)", systemImage: "link")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                }
            }
        }
    }
}

struct ExpenseDetail: View {
    let expenseID: String
    @Environment(LedgerSession.self) private var session
    @State private var editing: LedgerEntry?
    @State private var removing = false
    @State private var unmerging = false
    @State private var issue: String?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state,
                let entry = snapshot.entries.first(where: { $0.id == expenseID && !$0.isReversed })
            {
                List {
                    if let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
                    if let group = entry.mergeID {
                        members(snapshot.entries.filter { $0.mergeID == group }, current: entry)
                    }
                    Section {
                        LabeledContent(entry.title, value: entry.businessDay)
                        PlanValueLine("原付款 · \(entry.accountName)", amount: Yuan.format(entry.amountFen))
                        if entry.refundedFen > 0 {
                            PlanValueLine("商户退款", amount: Yuan.format(entry.refundedFen))
                        }
                        PlanValueLine("计入支出和预算", amount: Yuan.format(entry.expenseFen), emphasis: true)
                    } header: {
                        Text("当前消费")
                    } footer: {
                        if entry.refundedFen > 0 {
                            Text("新退款先抵个人份额和已转自担的余额，再抵其他待收。已收回的部分会保留。")
                        }
                    }
                    if entry.splitID != nil { portions(entry, today: snapshot.plan.window.today) }
                    actions(entry)
                }
                .sheet(item: $editing) { original in
                    AmountVisibilityGate { ExpenseSplitEditor(entry: original, snapshot: snapshot) }
                }
            } else {
                ContentUnavailableView("找不到这笔消费", systemImage: "doc.text.magnifyingglass")
            }
        }
        .navigationTitle("拆分与回款")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }

    @ViewBuilder private func portions(_ entry: LedgerEntry, today: String) -> some View {
        let personal = entry.expenseParts.filter { $0.kind == .personal }
        if !personal.isEmpty {
            Section("自己承担") {
                ForEach(personal) { part in
                    VStack(alignment: .leading, spacing: 4) {
                        PlanValueLine(part.category?.path ?? "未分类", amount: Yuan.format(part.netFen))
                        let labels = [
                            cleaned(part.name), part.project?.name,
                            part.refundedFen > 0 ? "已退 \(Yuan.format(part.refundedFen))" : nil,
                        ].compactMap { $0 }
                        if !labels.isEmpty {
                            Text(labels.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        if !entry.claims.isEmpty {
            Section {
                ForEach(entry.claims) { claim in
                    NavigationLink {
                        ExpenseClaimView(expenseID: entry.id, partID: claim.id)
                    } label: {
                        ClaimLabel(claim: claim, today: today)
                    }
                }
            } header: {
                Text("代付与报销 · 剩余待收")
            } footer: {
                Text("点选一项可关联已有到账流水、登记回款或将未收部分转为自担。")
            }
        }
    }

    @ViewBuilder private func actions(_ entry: LedgerEntry) -> some View {
        Section {
            if entry.hasClaimActivity {
                Text("修改拆分前，请先撤销相关回款或将已自担的份额恢复为待收。")
            } else {
                if entry.fundLinked || entry.linkedWish != nil {
                    Text("这笔支出已关联资金跟踪或心愿，解除关联后才能重新拆分。")
                } else {
                    Button(entry.splitID == nil ? "拆分、代付或报销" : "编辑拆分", systemImage: "square.and.pencil") {
                        editing = entry
                    }.accessibilityIdentifier("expenses.split")
                }
                if entry.splitID != nil {
                    Button("取消拆分", role: .destructive) { removing = true }
                        .confirmationDialog("恢复原分类和项目？", isPresented: $removing, titleVisibility: .visible) {
                            Button("确认取消拆分", role: .destructive) { change(entry, unmerge: false) }
                            Button("返回", role: .cancel) {}
                        } message: {
                            Text("将撤销待收安排，原付款扣除退款后全部计入个人支出。账户余额保持不变。")
                        }
                }
            }
        }.disabled(session.saving)
    }

    private func members(_ entries: [LedgerEntry], current: LedgerEntry) -> some View {
        Section("合并消费") {
            ExpenseGroupSummary(members: entries)
            ForEach(entries) { item in
                if item.id == current.id {
                    PlanValueLine("当前 · \(item.title)", amount: Yuan.format(item.expenseFen))
                } else {
                    ExpenseRow(entry: item)
                }
            }
            Button("解除合并") { unmerging = true }
                .disabled(session.saving)
                .confirmationDialog("解除这组消费的合并？", isPresented: $unmerging, titleVisibility: .visible) {
                    Button("解除合并") { change(current, unmerge: true) }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("保留每一笔付款、拆分和回款记录。")
                }
        }
    }

    private func change(_ entry: LedgerEntry, unmerge: Bool) {
        issue = nil
        Task {
            do {
                try await session.save { store in
                    if unmerge {
                        try await store.unmergeExpenses(entry)
                    } else {
                        try await store.clearExpenseSplit(entry)
                    }
                }
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
