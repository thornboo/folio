import SwiftUI

extension RuleSuggestion {
    var reason: String { "近 90 天，\(count) 次手动分类都选了「\(category.path)」。" }
}

/// Show the strongest candidate beside the review that motivated it. The
/// complete list and privacy controls remain in the automatic rules screen.
struct HabitHighlights: View {
    @Environment(LedgerSession.self) private var ledger
    @State private var editor: RuleEditorRequest?
    @State private var preparing = false
    @State private var failed = false

    var body: some View {
        let suggestions = ledger.habits.suggestions
        if let first = suggestions.first {
            VStack(alignment: .leading, spacing: 10) {
                FolioSectionHeader("分类规则建议") {
                    NavigationLink(value: LedgerDestination.rules) {
                        Text(suggestions.count > 1 ? "全部 \(suggestions.count) 条" : "管理")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityIdentifier("habits.manage")
                }
                HabitSuggestionCard(suggestion: first) { open(first) }
                    .disabled(preparing)
            }
            .sheet(item: $editor) { request in
                AmountVisibilityGate { RuleEditor(request: request) }
            }
            .alert("建议已变化", isPresented: $failed) {
                Button("好") {}
            } message: {
                Text("请查看最新的分类选择。这次没有启用规则。")
            }
        }
    }

    private func open(_ suggestion: RuleSuggestion) {
        guard !preparing else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let book = try await ledger.ruleBook()
                try ledger.habits.validate(suggestion, in: ledger)
                editor = RuleEditorRequest(book: book, previous: nil, suggestion: suggestion)
            } catch {
                failed = true
                await ledger.habits.refresh(in: ledger)
            }
        }
    }
}

struct HabitSuggestionCard: View {
    @Environment(LedgerSession.self) private var ledger
    let suggestion: RuleSuggestion
    let open: () -> Void
    @State private var failed = false

    var body: some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    FolioIconBadge(symbol: "tag.fill", color: FolioTheme.accent, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(suggestion.source.merchant).font(.headline)
                            .accessibilityIdentifier("habits.merchant")
                        Text(suggestion.source.details).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("下次手动分类后提醒", systemImage: "clock") { hide(.later(suggestion)) }
                            .accessibilityIdentifier("habits.later")
                        Button("不再建议此来源", systemImage: "eye.slash") { hide(.mute(suggestion)) }
                            .accessibilityIdentifier("habits.mute")
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("管理这条建议")
                    .accessibilityIdentifier("habits.options")
                }
                Text(suggestion.reason)
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("habits.reason")
                FolioDivider(inset: 0)
                Button(action: open) {
                    HStack {
                        Text("查看规则草稿").font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                        Spacer()
                        Text("未启用").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("habits.draft")
            }
        }
        .privacySensitive()
        .alert("未能保存选择", isPresented: $failed) {
            Button("好") {}
        } message: {
            Text("请重新打开自动分类后再试。")
        }
    }

    private func hide(_ choice: HabitPreferences.Change) {
        Task {
            do { try await ledger.habits.change(choice, in: ledger) } catch { failed = true }
        }
    }
}

struct HabitControls: View {
    @Environment(LedgerSession.self) private var ledger
    @State private var failed = false
    @State private var saving = false

    var body: some View {
        let habits = ledger.habits
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(get: { habits.enabled }, set: { change(.learning($0)) })) {
                    Label("学习分类习惯", systemImage: "sparkles")
                        .font(.headline)
                }
                .disabled(saving || !habits.ready)
                .accessibilityIdentifier("habits.learn")
                Text("只在本机查看近 90 天的手动分类。同一商户、平台、导入账号和扣款账户至少 3 笔选择一致，才会建议规则。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("不发送给模型。启用规则须另行确认，关闭学习不影响已启用的规则。")
                    .font(.footnote).foregroundStyle(.secondary)
                if habits.unavailable {
                    Text("暂时无法读取本机建议。请检查设备时间和账本状态。")
                        .font(.footnote).foregroundStyle(FolioTheme.warning)
                    Button("重新读取") { Task { await habits.refresh(in: ledger) } }
                } else if habits.enabled && !habits.loading && habits.suggestions.isEmpty {
                    Label("暂时没有新的建议", systemImage: "checkmark.circle")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("habits.empty")
                }
                if habits.hasDismissals {
                    Button("恢复已忽略的建议") { change(.resetDismissals) }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                        .disabled(saving).accessibilityIdentifier("habits.reset")
                }
            }
        }
        .alert("未能更新学习设置", isPresented: $failed) {
            Button("好") {}
        } message: {
            Text("请核对当前状态后再试。")
        }
    }

    private func change(_ choice: HabitPreferences.Change) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await ledger.habits.change(choice, in: ledger) } catch {
                await ledger.habits.refresh(in: ledger)
                failed = true
            }
        }
    }
}
