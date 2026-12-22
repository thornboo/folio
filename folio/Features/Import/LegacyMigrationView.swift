import SwiftUI
import UniformTypeIdentifiers

struct LegacyMigrationView: View {
    private let mode: StatementMode

    init(mode: StatementMode = .standard) {
        self.mode = mode
    }

    private struct Selection: Identifiable {
        let id = UUID()
        let url: URL
        let provider: LegacyProvider
    }

    @Environment(LedgerSession.self) private var session
    @State private var provider = LegacyProvider.iCost
    @State private var picking = false
    @State private var selected: Selection?
    @State private var issue: String?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                List {
                    if let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
                    Section {
                        Picker("原记账应用", selection: $provider) {
                            ForEach(LegacyProvider.allCases) { source in Text(source.title).tag(source) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("migration.provider")
                        if snapshot.accounts.isEmpty && mode == .trial {
                            Text("请退出试读，先在资产中添加收付款账户。")
                        } else if snapshot.accounts.isEmpty {
                            NavigationLink("先添加收付款账户", value: LedgerDestination.openingGuide)
                        } else {
                            Button("选择\(provider.title)导出文件", systemImage: "doc.badge.plus") {
                                issue = nil
                                picking = true
                            }
                            .accessibilityIdentifier("migration.pick")
                        }
                    } header: {
                        Text(mode == .trial ? "试读旧账本" : "迁移旧账本")
                    } footer: {
                        Text("选择原应用导出的 CSV、TSV 或 XLSX 明细。鲨鱼记账也支持制表符文本格式的 XLS。文件在本机读取，预览不会改动账本。")
                    }
                    if mode == .trial {
                        Text("本次只核对文件和现有账本。退出试读后，账户映射和逐笔选择会一并丢弃。")
                    } else {
                        Section("迁移前") {
                            Text("请按实际收付款账户核对开账时间。期初余额已包含的收支只补入历史统计，之后的流水会改变余额。")
                            Text("已在 folio 记过的付款可以关联。建议先导出一份账本备份，保留旧应用的原始文件。")
                            NavigationLink("备份与恢复", value: LedgerDestination.backup)
                        }
                    }
                    if mode == .standard && !snapshot.legacyBatches.isEmpty {
                        Section("迁移记录") {
                            ForEach(snapshot.legacyBatches) { batch in
                                NavigationLink {
                                    LegacyBatchView(id: batch.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        LabeledContent(batch.provider.title, value: batch.undone ? "已撤销" : "已校验")
                                        Text(
                                            "\(batch.createdAt.ledgerTime) · 新增 \(batch.totals.added) 笔 · 关联 \(batch.totals.matched) 笔"
                                        )
                                        .font(FolioFont.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .privacySensitive()
                .disabled(session.saving)
                .fileImporter(isPresented: $picking, allowedContentTypes: types) { result in
                    switch result {
                    case .success(let url): selected = Selection(url: url, provider: provider)
                    case .failure(let error):
                        if (error as? CocoaError)?.code != .userCancelled {
                            issue = ImportError.access.errorDescription
                        }
                    }
                }
                .sheet(item: $selected) { file in
                    AmountVisibilityGate {
                        LegacyPreviewView(url: file.url, provider: file.provider, mode: mode)
                    }
                }
            }
        }
        .navigationTitle(mode == .trial ? "试读旧账本" : "历史账本迁移")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var types: [UTType] {
        ImportCenter.types + [UTType.plainText, UTType(filenameExtension: "xls")].compactMap { $0 }
    }
}

struct LegacyBatchView: View {
    let id: String
    @Environment(LedgerSession.self) private var session
    @State private var retained: Set<String>?
    @State private var confirming = false
    @State private var issue: String?
    @State private var request = UUID()

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state,
                let batch = snapshot.legacyBatches.first(where: { $0.id == id })
            {
                List {
                    Section {
                        Label(
                            batch.undone ? "已撤销这批迁移" : "迁移已通过校验",
                            systemImage: batch.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
                        )
                        .font(FolioFont.headline)
                        .accessibilityIdentifier("migration.result")
                        LabeledContent(batch.provider.title, value: batch.createdAt.ledgerTime)
                        if batch.undone {
                            LabeledContent("撤销时保留", value: "\(batch.retained) 笔")
                        }
                    } footer: {
                        Text("下方记录迁移当时核对的金额，后续记账和撤销不会改写这份记录。")
                    }
                    LegacySummary(totals: batch.totals, balances: batch.balances)
                    if let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
                    if !batch.undone { undoSection(batch, snapshot: snapshot) }
                }
                .privacySensitive()
                .disabled(session.saving)
                .task(id: snapshot.revision) {
                    guard !batch.undone else { return }
                    confirming = false
                    retained = nil
                    do {
                        let ids = try await session.retainedImportEntries(batch.id, revision: snapshot.revision)
                        if !Task.isCancelled { retained = ids }
                    } catch {
                        if !Task.isCancelled { issue = messageForLedgerError(error) }
                    }
                }
            }
        }
        .navigationTitle("迁移结果")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func undoSection(_ batch: LegacyBatch, snapshot: LedgerSnapshot) -> some View {
        if let retained, !retained.isEmpty {
            Section("撤销时保留 \(retained.count) 笔") {
                ForEach(snapshot.entries.filter { retained.contains($0.id) }) { entry in
                    PlanValueLine("\(entry.businessDay) · \(entry.title)", amount: Yuan.format(entry.amountFen))
                }
            }
        }
        Section {
            Button("撤销这批迁移", role: .destructive) { confirming = true }
                .disabled(retained == nil)
                .accessibilityIdentifier("migration.undo")
                .confirmationDialog(
                    "撤销这批迁移？", isPresented: $confirming, titleVisibility: .visible, presenting: retained
                ) { ids in
                    Button("确认撤销", role: .destructive) {
                        Task {
                            do {
                                issue = nil
                                try await session.save {
                                    try await $0.undoImport(batch.id, requestID: request, expectedRetained: ids)
                                }
                            } catch { issue = messageForLedgerError(error) }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: { ids in
                    Text("将冲销本批独立新增的流水，已有流水仅解除这批来源。另有 \(ids.count) 笔需要保留。")
                }
        } footer: {
            Text("后来有其他凭据或关联的记录会保留。期初余额不会被撤销。")
        }
    }
}

struct LegacySummary: View {
    let totals: LegacyTotals
    let balances: [LegacyBalance]

    var body: some View {
        Section {
            LabeledContent("新增", value: "\(totals.added) 笔，其中历史 \(totals.historical) 笔")
            LabeledContent("关联已有流水", value: "\(totals.matched) 笔")
            LabeledContent("重复", value: "\(totals.duplicates) 笔")
            LabeledContent("跳过或未读取", value: "\(totals.skipped) 笔")
            if totals.pending > 0 {
                LabeledContent("待核对", value: "\(totals.pending) 笔").foregroundStyle(FolioTheme.warning)
            }
        } header: {
            Text("原表共 \(totals.total) 条记录")
        } footer: {
            Text("关联已有流水和重复记录不增加收支。待核对的记录暂不计入以下金额。")
        }
        Section("新增统计") {
            PlanValueLine("支出", amount: Yuan.format(totals.expenseFen))
            PlanValueLine("收入", amount: Yuan.format(totals.incomeFen))
            if totals.transferFen > 0 { PlanValueLine("转账，不计收支", amount: Yuan.format(totals.transferFen)) }
        }
        Section {
            change("可用现金", before: totals.cashBeforeFen, after: totals.cashAfterFen)
            ForEach(balances) { balance in
                change(
                    balance.credit ? "\(balance.name) · 欠款" : balance.name, before: balance.beforeFen,
                    after: balance.afterFen)
            }
        } header: {
            Text("迁移前 → 迁移后")
        } footer: {
            Text("历史收支只影响统计。信用账户以欠款表示，负数代表溢缴款。")
        }
    }

    private func change(_ title: String, before: Int64, after: Int64) -> some View {
        PlanValueLine(title, amount: "\(Yuan.format(before)) → \(Yuan.format(after))", emphasis: before != after)
    }
}
