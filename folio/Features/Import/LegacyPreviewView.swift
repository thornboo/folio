import SwiftUI

private struct LegacySelection: Equatable, Sendable {
    var options = LegacyOptions()
    var bounded = false
    var from = Date()
    var to = Date()

    func includes(_ row: LegacyRow) -> Bool {
        !bounded || (from <= row.date && row.date < (Calendar.current.date(byAdding: .day, value: 1, to: to) ?? to))
    }
}

private struct LegacyPreviewKey: Equatable, Sendable {
    let revision: UUID
    let selection: LegacySelection
}

private struct LegacyFile: Sendable {
    let document: LegacyExport
    let accountLabels: [String]
    let categories: [LegacyRow]
    let dates: ClosedRange<Date>?

    static func read(_ url: URL, provider: LegacyProvider) async throws -> Self {
        let document = try await LegacyReader.read(url, provider: provider)
        var labels = Set<String>()
        var categories = [LegacyCategoryKey: LegacyRow]()
        for row in document.rows {
            labels.insert(row.account ?? "")
            if row.kind == .transfer { labels.insert(row.destination ?? "") }
            if row.kind == .income || row.kind == .expense { categories[.init(row: row)] = row }
        }
        let days = document.rows.map { Calendar.current.startOfDay(for: $0.date) }
        let range: ClosedRange<Date>?
        if let from = days.min(), let to = days.max() { range = from...to } else { range = nil }
        return Self(
            document: document, accountLabels: labels.sorted(),
            categories: categories.sorted { ($0.key.kind.rawValue, $0.key.path) < ($1.key.kind.rawValue, $1.key.path) }
                .map(\.value),
            dates: range)
    }
}

private struct LegacyCalculation: Sendable {
    let key: LegacyPreviewKey
    let preview: LegacyPreview
    let pending: [LegacyItem]
    let excluded: Int

    /// Never remove source rows before matching. Their original occurrence
    /// numbers disambiguate legitimate equal payments in overlapping exports.
    static func make(_ file: LegacyFile, key: LegacyPreviewKey, snapshot: LedgerSnapshot) async throws -> Self {
        var options = key.selection.options
        var excluded = 0
        if key.selection.bounded {
            for row in file.document.rows where !key.selection.includes(row) {
                options.choices[row.row] = .skip
                excluded += 1
            }
        }
        try Task.checkCancellation()
        let preview = try LegacyPlanner.preview(file.document, options: options, snapshot: snapshot)
        return Self(key: key, preview: preview, pending: preview.items.filter(\.needsReview), excluded: excluded)
    }
}

struct LegacyPreviewView: View {
    let url: URL
    let provider: LegacyProvider
    let mode: StatementMode
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @State private var file: LegacyFile?
    @State private var selection = LegacySelection()
    @State private var result: LegacyCalculation?
    @State private var reviewing: LegacyItem?
    @State private var onlyPending = true
    @State private var skipAll = false
    @State private var confirming = false
    @State private var issue: String?
    @State private var saveFailure: String?
    @State private var saved: String?

    var body: some View {
        NavigationStack {
            Group {
                if let saved {
                    LegacyBatchView(id: saved)
                } else if let file, case .ready(let snapshot) = session.state {
                    preview(file, snapshot: snapshot)
                        .navigationTitle(mode == .trial ? "\(provider.title) 只读试导入" : "\(provider.title) 迁移预览")
                } else if let issue {
                    ContentUnavailableView("无法读取账单", systemImage: "doc.badge.ellipsis", description: Text(issue))
                } else {
                    ProgressView("正在读取原账本")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(saved == nil ? "取消" : "完成") { dismiss() }.disabled(session.saving)
                }
            }
            .task {
                guard file == nil else { return }
                do {
                    let data = try await LegacyFile.read(url, provider: provider)
                    guard !Task.isCancelled else { return }
                    if let dates = data.dates {
                        selection.from = dates.lowerBound
                        selection.to = dates.upperBound
                    }
                    file = data
                } catch {
                    if !Task.isCancelled { issue = FolioIssue.file.message(error) }
                }
            }
        }
        .interactiveDismissDisabled(session.saving)
        .alert("未能迁移", isPresented: Binding(get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(saveFailure ?? "")
        }
    }

    private func preview(_ file: LegacyFile, snapshot: LedgerSnapshot) -> some View {
        let key = LegacyPreviewKey(revision: snapshot.revision, selection: selection)
        let current = result?.key == key ? result : nil
        return List {
            if let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
            if mode == .trial, let current, issue == nil {
                TrialSummary(current.preview.totals, outside: current.excluded)
            }
            if !file.document.warnings.isEmpty {
                Section("文件提示") {
                    ForEach(file.document.warnings, id: \.self) { Text($0).foregroundStyle(FolioTheme.warning) }
                }
            }
            if !file.document.rows.isEmpty {
                settings(file, snapshot: snapshot, current: current)
            }
            if !file.document.skipped.isEmpty {
                Section {
                    DisclosureGroup("未读取 \(file.document.skipped.count) 行 · 查看原因") {
                        ForEach(file.document.skipped) { row in
                            LabeledContent("第 \(row.row) 行", value: row.reason)
                        }
                    }
                } footer: {
                    Text("这些行不会写入，请检查原文件。")
                }
            }
            if let current {
                LegacySummary(totals: current.preview.totals, balances: current.preview.balances)
                rows(current)
            } else if issue == nil {
                ProgressView("正在匹配账户和核对重复流水")
            }
        }
        .privacySensitive()
        .disabled(session.saving)
        .safeAreaInset(edge: .bottom) {
            if mode == .standard, let current {
                actions(current)
            }
        }
        .task(id: key) {
            issue = nil
            confirming = false
            skipAll = false
            if let previous = result?.key, previous.revision != key.revision {
                reviewing = nil
                result = nil
                selection.options.choices = selection.options.choices.filter { $0.value == .skip }
                if selection != key.selection { return }
            }
            do {
                let next = try await LegacyCalculation.make(file, key: key, snapshot: snapshot)
                guard !Task.isCancelled else { return }
                result = next
            } catch {
                if !Task.isCancelled {
                    result = nil
                    issue = messageForLedgerError(error)
                }
            }
        }
        .sheet(item: $reviewing) { item in
            AmountVisibilityGate {
                LegacyRowView(item: item, snapshot: snapshot, options: $selection.options)
            }
        }
    }

    @ViewBuilder private func settings(_ file: LegacyFile, snapshot: LedgerSnapshot, current: LegacyCalculation?)
        -> some View
    {
        Section {
            Toggle("仅补开账前的历史", isOn: $selection.options.historyOnly)
                .accessibilityIdentifier("migration.history")
            Toggle("保留备注", isOn: $selection.options.includeNotes)
            Toggle("将原账本名用作项目", isOn: $selection.options.booksAsProjects)
            if let dates = file.dates, dates.lowerBound < dates.upperBound {
                Toggle("按日期选择", isOn: $selection.bounded)
                if selection.bounded {
                    DatePicker(
                        "从", selection: $selection.from, in: dates.lowerBound...selection.to, displayedComponents: .date
                    )
                    DatePicker(
                        "至", selection: $selection.to, in: selection.from...dates.upperBound, displayedComponents: .date
                    )
                    if let current { Text("范围外跳过 \(current.excluded) 笔").font(.footnote) }
                }
            }
        } header: {
            Text("迁移范围")
        } footer: {
            Text("仅补历史会跳过开账后的流水。日期按原账本的交易日计算。")
        }
        Section("原账本 → folio") {
            NavigationLink {
                LegacyMappingView(
                    labels: file.accountLabels, categories: file.categories, snapshot: snapshot,
                    suggested: result?.preview.accounts ?? [:], options: $selection.options)
            } label: {
                LabeledContent("账户与分类映射", value: "\(file.accountLabels.count) 个账户 · \(file.categories.count) 种分类")
            }
            .accessibilityIdentifier("migration.map")
        }
    }

    @ViewBuilder private func rows(_ current: LegacyCalculation) -> some View {
        let pending = current.pending.count
        let items = onlyPending && pending > 0 ? current.pending : current.preview.items
        Section {
            if pending > 0 {
                Picker("查看范围", selection: $onlyPending) {
                    Text("待核对 \(pending)").tag(true)
                    Text("全部").tag(false)
                }.pickerStyle(.segmented)
                Button("本次跳过全部待核对项", role: .destructive) { skipAll = true }
                    .accessibilityIdentifier("migration.skipPending")
                    .confirmationDialog("跳过 \(pending) 笔待核对记录？", isPresented: $skipAll, titleVisibility: .visible) {
                        Button("确认跳过", role: .destructive) {
                            var choices = selection.options.choices
                            for item in current.pending { choices[item.id] = .skip }
                            selection.options.choices = choices
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("跳过的记录不会计入收支或余额。确认迁移前可在明细中重新选择。")
                    }
            }
            if selection.options.choices.values.contains(.skip) {
                Button("恢复手动跳过的记录") {
                    selection.options.choices = selection.options.choices.filter { $0.value != .skip }
                }
            }
            ForEach(items) { item in
                Button {
                    reviewing = item
                } label: {
                    LegacyRowLabel(item: item, inRange: selection.includes(item.row))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("migration.row.\(item.id)")
                .disabled(!selection.includes(item.row))
            }
        } header: {
            Text("交易明细 · \(items.count) 笔")
        }
    }

    private func actions(_ current: LegacyCalculation) -> some View {
        let preview = current.preview
        let totals = preview.totals
        let title = totals.pending > 0 ? "还有 \(totals.pending) 笔待核对" : (preview.canSave ? "确认迁移" : "没有需要写入的流水")
        return Button(title) { confirming = true }
            .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
            .disabled(!preview.canSave || session.saving)
            .accessibilityIdentifier("migration.confirm")
            .padding().background(.bar)
            .confirmationDialog("将这批旧账写入 folio？", isPresented: $confirming, titleVisibility: .visible) {
                Button("写入并校验") { commit(current) }
                Button("返回核对", role: .cancel) {}
            } message: {
                Text(
                    "新增 \(totals.added) 笔，关联 \(totals.matched) 笔，重复 \(totals.duplicates) 笔，跳过或未读取 \(totals.skipped) 笔。可用现金从 \(Yuan.format(totals.cashBeforeFen)) 变为 \(Yuan.format(totals.cashAfterFen))。"
                )
            }
    }

    private func commit(_ current: LegacyCalculation) {
        guard mode == .standard else { return }
        Task {
            guard case .ready(let snapshot) = session.state, snapshot.revision == current.key.revision,
                selection == current.key.selection, !session.saving
            else {
                saveFailure = LegacyMigrationError.stale.errorDescription
                return
            }
            do {
                try await session.save { store in
                    _ = try await store.commitLegacy(current.preview)
                }
                saved = current.preview.id.uuidString
            } catch { saveFailure = messageForLedgerError(error) }
        }
    }
}
