import SwiftUI

struct ImportPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    let snapshot: LedgerSnapshot
    private let accounts: [ImportAccount]
    private let shared: SharedBatch?
    private let authorization: InboxStatementPlan?
    private let dateRange: String?
    @State private var preview: ImportPreview
    @State private var options: ImportOptions
    @State private var selected: ImportProposal?
    @State private var issue: String?
    @State private var request = UUID()
    @State private var refreshNeeded = false

    init(
        initial: ImportPreview, snapshot: LedgerSnapshot, shared: SharedBatch? = nil,
        authorization: InboxStatementPlan? = nil
    ) {
        self.shared = shared
        self.authorization = authorization
        self.snapshot = snapshot
        accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
        let dates = initial.document.lines.map(\.date)
        if let first = dates.min(), let last = dates.max() {
            let start = BusinessDay.local(first)
            let end = BusinessDay.local(last)
            dateRange = start == end ? start : start + " 至 " + end
        } else {
            dateRange = nil
        }
        _preview = State(initialValue: authorization?.preview ?? initial)
        _options = State(initialValue: authorization?.preview.options ?? initial.options)
    }

    private var updating: Bool { options != preview.options }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    summary
                    if let limits = authorization?.limits {
                        Section("仅授权当前文件") {
                            LabeledContent(
                                "允许账户",
                                value: accounts.filter { limits.accounts.contains($0.id) }.map(\.name).joined(
                                    separator: "、"))
                            LabeledContent("单笔上限", value: Yuan.format(limits.singleFen))
                            LabeledContent("总额上限", value: Yuan.format(limits.totalFen))
                        }
                    } else if preview.importCount > 0 || refreshNeeded {
                        mapping
                    }
                    if !preview.items.isEmpty {
                        Section("交易明细 · \(preview.items.count) 笔") {
                            ForEach(preview.items) { proposal in
                                if authorization != nil {
                                    row(proposal)
                                } else {
                                    Button {
                                        selected = proposal
                                    } label: {
                                        row(proposal)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("preview.row.\(proposal.id)")
                                }
                            }
                        }
                    }
                    if !preview.document.skipped.isEmpty {
                        Section("未读取的行") {
                            ForEach(preview.document.skipped) { row in
                                LabeledContent("第 \(row.row) 行", value: row.reason)
                            }
                        }
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .disabled(session.saving)
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(session.saving)
                        .accessibilityIdentifier("preview.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if session.saving || updating {
                        ProgressView()
                    } else {
                        Button(authorization == nil ? "确认导入" : "授权本批入账") { save() }
                            .disabled(preview.importCount == 0 || refreshNeeded)
                            .accessibilityIdentifier("preview.confirm")
                    }
                }
            }
            .sheet(item: $selected) { proposal in
                ImportLineEditor(
                    proposal: proposal, account: accounts.first { $0.id == proposal.accountID }?.name,
                    existing: matchedEntry(proposal), rule: preview.ruleNotices[proposal.id], options: $options)
            }
            .alert("请重新核对", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
        .task(id: options) {
            guard updating else { return }
            await refresh()
        }
    }

    private var summary: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preview.document.source.name).font(.title3.bold())
                        if let dateRange { Text(dateRange).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Text("重复 \(preview.duplicates) · 跳过 \(preview.skipped)")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("preview.skipped")
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    metric("新入账", preview.newCount, .primary)
                    metric("关联已有", preview.matchedCount, .blue)
                    metric("待确认", preview.reviewCount, preview.reviewCount == 0 ? .secondary : .orange)
                }
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    amount("新增支出", preview.expenseFen)
                    amount("新增收入", preview.incomeFen)
                }
                if preview.historyCount > 0 {
                    Text("含 \(preview.historyCount) 笔开账前的收支，不影响余额。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if preview.settlementCount > 0 {
                    Label("将核销 \(preview.settlementCount) 笔资金跟踪", systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(FolioTheme.accent)
                }
                if preview.automaticCount > 0 {
                    Label(
                        authorization == nil
                            ? "本机规则将分类 \(preview.automaticCount) 笔，可点开明细调整。" : "本机规则将分类 \(preview.automaticCount) 笔。",
                        systemImage: "tag"
                    )
                    .font(.footnote).foregroundStyle(FolioTheme.accent)
                    .accessibilityIdentifier("preview.ruleCount")
                }
            }.padding(.vertical, 6).monospacedDigit()
        } footer: {
            if preview.importCount == 0 {
                Text("没有新流水可导入。").accessibilityIdentifier("preview.noChanges")
            } else if authorization != nil {
                Text("只记入核实的支出，其余流水进入待确认或按标记跳过。需要逐笔修改时，请取消后选择手动核对。")
            } else {
                Text("仅新入账的记录计入收支。点开下方明细可改分类、留待确认或跳过。")
            }
        }
    }

    private func metric(_ label: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(value)").font(.system(.title, design: .rounded, weight: .bold)).foregroundStyle(color)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(label) \(value) 笔")
        .accessibilityIdentifier("preview.count.\(label)")
    }

    private func amount(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Yuan.format(value)).font(.headline).minimumScaleFactor(0.55).lineLimit(1)
                .accessibilityIdentifier("preview.amount.\(label)")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mapping: some View {
        Section {
            ForEach(preview.document.methods, id: \.self) { method in
                if method.contains("••••") {
                    LabeledContent(method, value: "逐笔核对")
                } else {
                    Picker(
                        method,
                        selection: Binding(
                            get: { options.accounts[method] ?? preview.accounts[method] ?? "" },
                            set: { options.accounts[method] = $0 }
                        )
                    ) {
                        Text("待确认").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }.accessibilityIdentifier("preview.account.\(method)")
                }
            }
            if preview.items.contains(where: { $0.historical }) {
                Toggle("补录开账前的现金收支", isOn: $options.includeHistory)
                    .accessibilityIdentifier("preview.history")
            }
            if !preview.items.isEmpty {
                Toggle("全部留待确认", isOn: $options.reviewAll).accessibilityIdentifier("preview.defer")
            }
            if refreshNeeded {
                Button("重新读取账本") { Task { await refresh() } }.disabled(session.saving)
            }
        } header: {
            if !preview.items.isEmpty { Text("实际收付款账户") }
        } footer: {
            if !preview.items.isEmpty {
                Text("请核对实际扣款卡或钱包。相同支付方式会沿用本机已确认的选择。\(preview.items.contains { $0.historical } ? "补录历史只用于统计。" : "")")
            }
        }
    }

    private func row(_ proposal: ImportProposal) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(proposal.line.merchant).fontWeight(.medium).lineLimit(1)
                    Text(proposal.line.compactTime).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                Text(
                    proposal.needsReview
                        ? proposal.detail
                        : proposal.line.method + " · " + (proposal.category ?? proposal.line.flowTitle)
                )
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let notice = preview.ruleNotices[proposal.id] {
                    Text(notice.exclusion.map { "未套用规则 · \($0)" } ?? "自动分类 · \(notice.category.path)")
                        .font(.caption).foregroundStyle(notice.applies ? FolioTheme.accent : .secondary)
                        .accessibilityIdentifier("preview.rule.\(proposal.id)")
                }
            }
            Spacer(minLength: 3)
            VStack(alignment: .trailing, spacing: 5) {
                Text(Yuan.format(proposal.line.amountFen)).monospacedDigit()
                    .fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.6)
                Text(proposal.label).font(.caption.weight(.medium)).foregroundStyle(proposal.tint)
            }.layoutPriority(1)
            if authorization == nil {
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4).contentShape(Rectangle())
    }

    private func matchedEntry(_ item: ImportProposal) -> LedgerEntry? {
        guard case .match(let id) = item.decision else { return nil }
        return snapshot.entries.first { $0.id == id }
    }

    private func refresh() async {
        let requested = options
        do {
            let newPreview = try await session.previewImport(preview.document, options: requested)
            guard !Task.isCancelled, requested == options else { return }
            preview = newPreview
            refreshNeeded = false
        } catch {
            guard !Task.isCancelled, requested == options else { return }
            issue = messageForLedgerError(error)
            options = preview.options
            refreshNeeded = true
        }
    }

    private func save() {
        guard !session.saving, !updating, !refreshNeeded, preview.importCount > 0 else { return }
        let current = preview
        Task {
            do {
                if let authorization {
                    try await session.commitInboxStatement(authorization)
                } else {
                    try await session.commitImport(current, requestID: request)
                }
                if let shared { await session.inbox.remove(shared.files) }
                dismiss()
            } catch {
                issue = messageForLedgerError(error)
                if authorization != nil {
                    refreshNeeded = true
                    issue = "本次授权已失效或未完成，请返回收件箱重新核对。"
                } else if error as? ImportError == .stale {
                    refreshNeeded = true
                }
            }
        }
    }
}

private struct ImportLineEditor: View {
    @Environment(\.dismiss) private var dismiss
    let proposal: ImportProposal
    let account: String?
    let existing: LedgerEntry?
    let rule: ImportRuleNotice?
    @Binding var options: ImportOptions

    var body: some View {
        let line = proposal.line
        NavigationStack {
            Form {
                Section {
                    LabeledContent("商户", value: line.merchant)
                    LabeledContent(line.flowTitle, value: Yuan.format(line.amountFen))
                    LabeledContent("交易时间", value: line.timeLabel)
                    LabeledContent("支付方式", value: line.method)
                    LabeledContent("实际账户", value: account ?? "待确认")
                    if let existing {
                        LabeledContent("关联账单", value: existing.title + " · " + existing.localTimeLabel)
                    }
                } header: {
                    Text("文件第 \(line.row) 行")
                } footer: {
                    Text(proposal.detail)
                }
                if proposal.decision != .duplicate {
                    Section {
                        if let kind = line.kind.ordinary, !proposal.isMatch && !options.excluded.contains(line.row) {
                            Picker(
                                "分类",
                                selection: Binding(
                                    get: { options.categories[line.row] ?? proposal.category ?? "" },
                                    set: { options.categories[line.row] = $0 }
                                )
                            ) {
                                Text("未分类").tag("")
                                ForEach(kind.categories, id: \.self) { Text($0).tag($0) }
                            }.accessibilityIdentifier("preview.category")
                        }
                        if let rule, rule.applies, options.categories[line.row] == nil,
                            !options.excluded.contains(line.row), !options.deferred.contains(line.row)
                        {
                            LabeledContent("本机规则", value: rule.category.path)
                            Button("本笔保持未分类") { options.categories[line.row] = "" }
                                .accessibilityIdentifier("preview.skipRule")
                        }
                        if !options.reviewAll && !options.excluded.contains(line.row)
                            && (!proposal.needsReview || options.deferred.contains(line.row))
                        {
                            Toggle("留待确认", isOn: membership(\.deferred)).accessibilityIdentifier("preview.deferLine")
                        }
                        Toggle("跳过本笔", isOn: membership(\.excluded)).accessibilityIdentifier("preview.exclude")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .navigationTitle("流水详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("preview.done")
                }
            }
        }
    }

    private func membership(_ path: WritableKeyPath<ImportOptions, Set<Int>>) -> Binding<Bool> {
        Binding(
            get: { options[keyPath: path].contains(proposal.id) },
            set: { selected in
                if selected {
                    options[keyPath: path].insert(proposal.id)
                } else {
                    options[keyPath: path].remove(proposal.id)
                }
            })
    }
}
