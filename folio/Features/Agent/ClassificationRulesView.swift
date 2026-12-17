import SwiftUI

/// Read-only until the separate approval or pause screen is confirmed.
struct ClassificationRulesView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @State private var book: RuleBook?
    @State private var editor: RuleEditorRequest?
    @State private var stopping: RuleVersion?
    @State private var records: RuleVersion?
    @State private var failure: String?
    @State private var busy = false
    @State private var reload = 0

    private var revision: UUID? {
        if case .ready(let data) = ledger.state { return data.revision }
        return nil
    }

    var body: some View {
        Group {
            if phase != .active {
                Color.clear
            } else if let book {
                rules(book)
            } else if failure != nil {
                ContentUnavailableView {
                    Label("暂时无法读取规则", systemImage: "lock")
                } description: {
                    Text("请确认账本已解锁，再试一次。")
                } actions: {
                    Button("重试") { reload += 1 }
                }
            } else {
                ProgressView("正在核对规则")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .folioCanvasBackground()
        .navigationTitle("自动分类")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task(id: reload) { await refresh() }
        .onChange(of: phase) {
            if phase == .active {
                reload += 1
            } else {
                book = nil
                editor = nil
                stopping = nil
                records = nil
            }
        }
        .onChange(of: revision) {
            if revision != book?.scope.revision { reload += 1 }
        }
        .sheet(item: $editor, onDismiss: { reload += 1 }) { request in
            AmountVisibilityGate { RuleEditor(request: request) }
        }
        .sheet(item: $records, onDismiss: { reload += 1 }) { version in
            AmountVisibilityGate {
                AgentActionSheet(personal: ledger, preferences: ledger.preferences, ruleID: version.ruleID)
            }
        }
        .confirmationDialog(
            "停用这条规则？", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
            titleVisibility: .visible, presenting: stopping
        ) { version in
            Button("确认停用", role: .destructive) { pause(version) }.accessibilityIdentifier("rules.confirmPause")
            Button("取消", role: .cancel) {}
        } message: { version in
            Text("之后导入「\(version.source.merchant)」的消费时将不再自动分类。已分类的记录会保留，可单独撤销。")
        }
    }

    private func rules(_ book: RuleBook) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                LedgerBanner {
                    Label("仅在本机运行", systemImage: "iphone")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                    let active = book.versions.count { book.status($0) == .active }
                    Text(active == 0 ? "还没有启用的规则" : "\(active) 条规则已启用")
                        .font(.title2.bold()).accessibilityIdentifier("rules.summary")
                    Text("确认导入时，只为符合条件的新支出补上分类。已有分类和历史账单保持原样。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(FolioTheme.danger)
                }
                if !book.trusted {
                    Text("设备时间有变化，自动分类已暂停。请核对时间并重新打开 folio。")
                        .font(.subheadline).foregroundStyle(FolioTheme.danger)
                } else if book.sources.isEmpty || book.categories.isEmpty {
                    FolioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("先准备一笔样例", systemImage: "doc.text.magnifyingglass").font(.headline)
                            Text(
                                book.sources.isEmpty
                                    ? "请先导入一笔带有明确商户、交易时间和流水号的支出，确认实际扣款账户。旧版本导入的摘要不能作为商户依据。"
                                    : "先在一笔支出上选定或新建分类，再来设置规则。"
                            )
                            .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Button {
                        editor = RuleEditorRequest(book: book, previous: nil)
                    } label: {
                        Label("新建规则", systemImage: "plus").font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("rules.add")
                }
                HabitControls()
                let suggestions = ledger.habits.suggestions
                if !suggestions.isEmpty && book.trusted && book.scope == suggestions.first?.scope {
                    FolioSectionHeader("分类规则建议", subtitle: "\(suggestions.count) 条")
                    ForEach(suggestions) { suggestion in
                        HabitSuggestionCard(suggestion: suggestion) {
                            editor = RuleEditorRequest(book: book, previous: nil, suggestion: suggestion)
                        }
                    }
                }
                if !book.versions.isEmpty { FolioSectionHeader("我的规则") }
                ForEach(book.versions) { rule in
                    RuleVersionCard(
                        rule: rule, status: book.status(rule),
                        canEdit: book.trusted && book.sources.contains(rule.source) && !book.categories.isEmpty,
                        edit: { editor = RuleEditorRequest(book: book, previous: rule) },
                        pause: { stopping = rule }, history: { records = rule })
                }
            }
            .frame(maxWidth: 640)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .disabled(busy)
        .refreshable { await refresh() }
    }

    private func refresh() async {
        guard phase == .active else { return }
        do {
            let value = try await ledger.ruleBook()
            guard phase == .active, !Task.isCancelled else { return }
            book = value
            failure = nil
        } catch {
            guard phase == .active, !Task.isCancelled else { return }
            book = nil
            failure = "请重新读取账本。"
        }
    }

    private func pause(_ rule: RuleVersion) {
        guard let book, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await ledger.pauseRule(rule, in: book)
                await refresh()
            } catch {
                await refresh()
                failure = "未能停用，请核对最新状态后重试。"
            }
        }
    }
}

private struct RuleVersionCard: View {
    let rule: RuleVersion
    let status: RuleVersion.Status
    let canEdit: Bool
    let edit: () -> Void
    let pause: () -> Void
    let history: () -> Void

    var body: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(rule.source.merchant).font(.title3.bold())
                    Spacer(minLength: 4)
                    Text(status.rawValue).font(.subheadline.weight(.medium))
                        .foregroundStyle(status == .active ? FolioTheme.positive : .secondary)
                        .accessibilityIdentifier("rules.status")
                }
                Text(rule.source.details).font(.subheadline).foregroundStyle(.secondary)
                Label(rule.category.path, systemImage: "tag").font(.headline)
                FolioDivider(inset: 0)
                VStack(alignment: .leading, spacing: 8) {
                    Text("本月已分类 \(Yuan.format(rule.usedFen)) / \(Yuan.format(rule.monthlyFen))")
                        .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(.primary)
                        .accessibilityIdentifier("rules.usage")
                    ProgressView(value: min(1, Double(rule.usedFen) / Double(max(1, rule.monthlyFen))))
                    Text("单笔上限 \(Yuan.format(rule.singleFen)) · 第 \(rule.revision) 版")
                    Text("到期时间 \(RuleTime.display(rule.expires))")
                }
                .font(.footnote).foregroundStyle(.secondary)
                if status == .unbound {
                    Text("恢复的规则需要在本机重新确认。").font(.footnote).foregroundStyle(.secondary)
                }
                FolioDivider(inset: 0)
                HStack(spacing: 14) {
                    Button("操作记录", action: history).accessibilityIdentifier("rules.history")
                    Spacer(minLength: 0)
                    if canEdit {
                        Button(status == .active ? "修改" : "重新授权", action: edit)
                            .accessibilityIdentifier("rules.edit")
                    }
                    if [.active, .clock, .unavailable].contains(status) {
                        Button("停用", role: .destructive, action: pause)
                            .accessibilityIdentifier("rules.pause")
                    }
                }
                .buttonStyle(.borderless)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
            }
        }
    }
}

extension RuleSource {
    var details: String { "\(provider.name) · \(scopeLabel) · \(accountName)" }
}

enum RuleTime {
    static func display(_ seconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy/M/d HH:mm '北京时间'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
    }
}
