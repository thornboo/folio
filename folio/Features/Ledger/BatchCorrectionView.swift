import SwiftUI

struct BatchCorrectionView: View {
    @Environment(LedgerSession.self) private var session
    @State private var query = ""
    @State private var selected = Set<String>()
    @State private var sourceAccount: String?
    @State private var category: String?
    @State private var change = BatchCorrection()
    @State private var merchant = ""
    @State private var preview: BatchCorrectionPreview?
    @State private var undoing: BatchCorrectionReceipt?
    @State private var issue: String?
    @State private var result: String?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                content(snapshot)
                    .sheet(item: $preview) { plan in
                        AmountVisibilityGate {
                            let titles = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0.title) })
                            BatchCorrectionReview(plan: plan, titles: titles) {
                                selected.removeAll()
                                change = BatchCorrection()
                                merchant = ""
                                result = "已修正 \(plan.rows.count) 笔支出，可在修正记录中撤销。"
                                preview = nil
                            }
                        }
                    }
            }
        }
        .privacySensitive()
        .navigationTitle("批量修正")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "撤销整批修正？",
            isPresented: Binding(
                get: { undoing != nil }, set: { if !$0 { undoing = nil } }
            ), presenting: undoing
        ) { receipt in
            Button("撤销整批", role: .destructive) { undo(receipt) }
            Button("取消", role: .cancel) {}
        } message: { receipt in
            Text("将恢复 \(receipt.count) 笔支出原有的\(receipt.summary)。若账单已有其他变化，整批都会保留。")
        }
        .alert("未能批量修正", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func content(_ snapshot: LedgerSnapshot) -> some View {
        let index = BatchCorrectionIndex(snapshot)
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = snapshot.entries.filter { entry in
            guard entry.kind == .expense, !entry.isReversed,
                sourceAccount == nil || sourceAccount == entry.draft.accountID,
                category == nil || category == (entry.classification?.categoryID ?? ""),
                keyword.isEmpty || entry.matchesLedgerSearch(keyword) || entry.businessDay.contains(keyword)
                    || entry.canonicalMerchant?.localizedCaseInsensitiveContains(keyword) == true
            else { return false }
            return (try? index.state(entry)) != nil
        }
        let visible = Set(entries.map(\.id))
        return List {
            if let result {
                Label(result, systemImage: "checkmark.circle").foregroundStyle(FolioTheme.accent)
            }
            if !snapshot.batchCorrections.isEmpty {
                Section {
                    DisclosureGroup("修正记录") {
                        ForEach(snapshot.batchCorrections) { receipt in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(receipt.count) 笔 · \(receipt.summary)")
                                    Text(receipt.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if receipt.undone {
                                    Text("已撤销").font(.footnote).foregroundStyle(.secondary)
                                } else {
                                    Button("撤销") { undoing = receipt }
                                        .buttonStyle(.borderless).accessibilityIdentifier("batch.undo")
                                }
                            }
                        }
                    }
                }
            }
            Section {
                Picker("原付款账户", selection: $sourceAccount) {
                    Text("全部账户").tag(nil as String?)
                    ForEach(snapshot.accounts) { Text($0.name).tag(Optional($0.id)) }
                    ForEach(snapshot.creditAccounts) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("原分类", selection: $category) {
                    Text("全部分类").tag(nil as String?)
                    Text("未分类").tag(Optional(""))
                    ForEach(snapshot.expenseCategories) { Text($0.path).tag(Optional($0.id)) }
                }
            } header: {
                Text("筛选支出")
            } footer: {
                Text("已隐藏有退款、拆分、合并、关联计划、自动分类或冲突的账单。更改筛选会保留已选项。")
            }
            correctionFields(snapshot)
            Section {
                if !entries.isEmpty {
                    HStack {
                        Button(visible.isSubset(of: selected) ? "取消选中筛选结果" : "全选筛选结果") {
                            if visible.isSubset(of: selected) {
                                selected.subtract(visible)
                            } else {
                                selected.formUnion(visible)
                            }
                            result = nil
                        }
                        Spacer()
                        Button("清空已选") { selected.removeAll() }.disabled(selected.isEmpty)
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text("没有符合条件的支出").foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    Button {
                        if !selected.insert(entry.id).inserted { selected.remove(entry.id) }
                        result = nil
                    } label: {
                        HStack {
                            let checked = selected.contains(entry.id)
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(checked ? FolioTheme.accent : FolioTheme.secondaryText)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.canonicalMerchant ?? entry.title).lineLimit(2)
                                Text("\(entry.businessDay) · \(entry.accountName) · \(entry.category ?? "未分类")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            FolioLedgerAmount(Yuan.format(entry.amountFen))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(selected.contains(entry.id) ? "已选择" : "未选择")
                    .accessibilityIdentifier("batch.entry")
                }
            } header: {
                Text("符合条件 \(entries.count) 笔 · 已选 \(selected.count) 笔")
            }
        }
        .disabled(session.saving)
        .searchable(text: $query, prompt: "搜索商户、备注或日期")
        .safeAreaInset(edge: .bottom) {
            Button("预览修正 · 已选 \(selected.count) 笔") {
                do {
                    var draft = change
                    draft.merchant = cleaned(merchant)
                    preview = try draft.preview(in: snapshot, entryIDs: selected)
                } catch {
                    issue = messageForLedgerError(error)
                }
            }
            .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
            .disabled(selected.isEmpty || session.saving)
            .padding().background(.bar)
            .accessibilityIdentifier("batch.preview")
        }
    }

    private func correctionFields(_ snapshot: LedgerSnapshot) -> some View {
        Section {
            Picker("分类", selection: $change.categoryID) {
                Text("不修改").tag(nil as String?)
                Text("改为未分类").tag(Optional(""))
                ForEach(BatchCorrection.categories(in: snapshot)) { Text($0.path).tag(Optional($0.id)) }
            }
            Picker("项目", selection: $change.projectID) {
                Text("不修改").tag(nil as String?)
                Text("移出项目").tag(Optional(""))
                ForEach(snapshot.projects) { Text($0.name).tag(Optional($0.id)) }
            }
            TextField("指定商户，留空不修改", text: $merchant)
                .accessibilityIdentifier("batch.merchant")
            Picker("付款账户", selection: $change.accountID) {
                Text("不修改").tag(nil as String?)
                ForEach(snapshot.accounts) { Text($0.name).tag(Optional($0.id)) }
            }
        } header: {
            Text("统一改为")
        } footer: {
            Text("商户只覆盖所选流水，保留原备注和凭证。更换付款账户仅适用于开账后、无关联的手工现金支出。")
        }
    }

    private func undo(_ receipt: BatchCorrectionReceipt) {
        Task {
            do {
                try await session.save { try await $0.undoBatchCorrection(receipt.id) }
                selected.removeAll()
                result = "已撤销对 \(receipt.count) 笔支出的修正。"
            } catch { issue = messageForLedgerError(error) }
        }
    }
}

private struct BatchCorrectionReview: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let plan: BatchCorrectionPreview
    let titles: [String: String]
    let saved: () -> Void
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("将修正 \(plan.rows.count) 笔支出，已略过无需修改的账单。")
                    if plan.accountName != nil {
                        Text("更换付款账户会冲销原流水，并以原金额、原时间重新记账。原流水可在历史记录中查看。")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(plan.rows) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(row.merchant ?? titles[row.id] ?? "支出").font(.headline)
                            Spacer()
                            FolioLedgerAmount(Yuan.format(row.amount))
                        }
                        Text("\(row.day) · \(row.accountName)").font(.caption).foregroundStyle(.secondary)
                        ForEach(plan.differences(row), id: \.self) { Text($0).font(.subheadline) }
                    }
                }
            }
            .navigationTitle("核对修改")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }.disabled(session.saving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("确认修正 \(plan.rows.count) 笔") {
                    Task {
                        do {
                            try await session.save { store in
                                try await store.applyBatchCorrection(plan)
                            }
                            saved()
                        } catch { issue = messageForLedgerError(error) }
                    }
                }
                .buttonStyle(FolioPrimaryActionStyle(fullWidth: true)).disabled(session.saving)
                .padding().background(.bar)
                .accessibilityIdentifier("batch.confirm")
            }
            .alert("未能批量修正", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
        .privacySensitive()
    }
}
