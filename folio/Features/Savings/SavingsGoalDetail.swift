import SwiftUI

struct SavingsGoalDetail: View {
    private enum Editor: String, Identifiable {
        case edit, reserve, suggested, transfer, withdraw
        var id: String { rawValue }
    }

    let goal: SavingsGoal
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let onOpenEntry: (LedgerEntry) -> Void
    @Environment(LedgerSession.self) private var session
    @State private var editor: Editor?
    @State private var issue: String?

    private var draft: SavingsDraft { goal.draft }
    private var book: SavingsBook { snapshot.savings }
    private var suggestion: Int64? { book.suggestionFen(for: goal, in: snapshot.plan) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SavingsBanner(balance: goal.reservedFen, monthly: goal.monthlyNetFen, hidden: $hidden)
                if hidden {
                    Text("显示金额后可存入、取出或调整计划。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if snapshot.accounts.isEmpty {
                    Text("先在「资产」添加银行卡或其他现金账户，就可以存入。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        action("原卡预留", symbol: "plus.circle.fill", editor: .reserve)
                        action("关联已有转账", symbol: "arrow.left.arrow.right", editor: .transfer)
                        action("取出", symbol: "minus.circle", editor: .withdraw)
                            .disabled(goal.reservedFen == 0)
                            .opacity(goal.reservedFen == 0 ? 0.45 : 1)
                    }
                }
                if !goal.positions.isEmpty { positions }
                if draft.targetFen != nil || draft.targetDay != nil || draft.hasSchedule { plan }
                if !goal.events.isEmpty { history }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle(draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(session.saving)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("编辑") { editor = .edit }
                .accessibilityIdentifier("savings.edit")
                .disabled(session.saving || hidden)
        }
        .sheet(item: $editor) { selection in
            AmountVisibilityGate {
                switch selection {
                case .edit:
                    SavingsGoalEditor(goal: goal)
                case .reserve, .suggested:
                    SavingsMoneyEditor(
                        goal: goal, snapshot: snapshot, mode: .reserve,
                        initialFen: selection == .suggested ? suggestion : nil)
                case .transfer:
                    SavingsMoneyEditor(goal: goal, snapshot: snapshot, mode: .transfer)
                case .withdraw:
                    SavingsMoneyEditor(goal: goal, snapshot: snapshot, mode: .withdraw)
                }
            }
        }
        .alert("未能更新储蓄", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private func action(_ title: String, symbol: String, editor selection: Editor) -> some View {
        let primary = selection == .reserve
        return Button {
            editor = selection
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.headline)
                Text(title).font(.footnote.weight(.semibold))
            }
            .foregroundStyle(primary ? .white : FolioTheme.accent)
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(
                primary ? FolioTheme.accent : FolioTheme.accentSoft, in: .rect(cornerRadius: FolioRadius.control))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("savings.\(selection.rawValue)")
    }

    private var positions: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("存放账户")
            FolioCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(snapshot.accounts) { account in
                        if let saved = goal.positions[account.id] {
                            let style = FolioCategoryStyle.forAccount(account.kind)
                            HStack {
                                FolioIconBadge(symbol: style.symbol, color: style.color, size: 34)
                                Text(account.name).font(.subheadline.weight(.medium))
                                Spacer()
                                Text(hidden ? "••••" : Yuan.format(saved))
                                    .font(.subheadline.bold()).monospacedDigit().privacySensitive()
                                    .accessibilityIdentifier("savings.position.\(account.name)")
                            }
                            if !hidden && book.reservedFen(in: account.id) > account.availableToPayFen {
                                Label("该账户余额不足以覆盖已存金额，请核对转账或取出记录。", systemImage: "exclamationmark.triangle")
                                    .font(.footnote).foregroundStyle(FolioTheme.warning)
                                    .accessibilityIdentifier("savings.shortfall")
                            }
                        }
                    }
                }
            }
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("储蓄计划") {
                if draft.hasSchedule && !hidden {
                    Button(draft.paused ? "恢复建议" : "暂停建议") {
                        var changed = draft
                        changed.paused.toggle()
                        update { try await $0.editSavingsGoal(goal, to: changed) }
                    }
                    .font(.subheadline.weight(.medium))
                    .accessibilityIdentifier(draft.paused ? "savings.resume" : "savings.pause")
                }
            }
            FolioCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    if let target = draft.targetFen {
                        LabeledContent("目标金额", value: hidden ? "••••" : Yuan.format(target)).privacySensitive()
                        if !hidden {
                            FolioProgressBar(
                                fraction: Double(goal.reservedFen) / Double(target),
                                tint: goal.reservedFen >= target ? FolioTheme.positive : FolioTheme.accent)
                        }
                    }
                    if let day = draft.targetDay { LabeledContent("目标日期", value: day) }
                    if let monthly = draft.monthlyFen {
                        LabeledContent("每月存入", value: hidden ? "••••" : Yuan.format(monthly)).privacySensitive()
                    }
                    if let percent = draft.incomePercent {
                        LabeledContent("按到账收入存入", value: hidden ? "••••" : "\(percent)%").privacySensitive()
                        if !hidden, let income = book.monthlyIncomeFen {
                            LabeledContent("本月已到账收入", value: Yuan.format(income)).privacySensitive()
                        }
                    }
                    if draft.hasSchedule && !hidden {
                        FolioDivider(inset: 0)
                        if let suggestion, suggestion > 0 {
                            Button {
                                editor = .suggested
                            } label: {
                                HStack {
                                    Label("本月建议再存 \(Yuan.format(suggestion))", systemImage: "sparkles")
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.bold())
                                }
                                .fontWeight(.semibold).foregroundStyle(FolioTheme.accent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("savings.suggestion")
                        } else {
                            Text(planNote).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.subheadline)
            }
        }
    }

    private var planNote: String {
        if draft.paused { return "已暂停建议，仍可手动存取。" }
        if let target = draft.targetFen, goal.reservedFen >= target { return "已达成储蓄目标。" }
        if !snapshot.plan.gaps.isEmpty || !snapshot.imports.pending.isEmpty { return "请先核对待确认的账单和扣款账户余额。" }
        if snapshot.plan.livingCostFen == nil { return "在资金计划中设置基本生活费后，可查看每月建议。" }
        if draft.incomePercent != nil && book.monthlyIncomeFen == 0 { return "本月还没有到账收入。" }
        return "本月暂时无需再存。"
    }

    private var history: some View {
        let entries = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("存取记录", subtitle: "\(goal.events.count) 条")
            FolioCard(padding: 16) {
                LazyVStack(spacing: 12) {
                    ForEach(goal.events) { event in
                        if event.id != goal.events.first?.id { FolioDivider(inset: 0) }
                        SavingsHistoryRow(
                            event: event, accounts: snapshot.accounts, hidden: hidden, canUndo: goal.canUndo(event),
                            entry: event.transferID.flatMap { entries[$0] }, onOpenEntry: onOpenEntry
                        ) {
                            update { try await $0.undoSavings(event, in: goal) }
                        }
                    }
                }
            }
        }
    }

    private func update(_ action: @escaping @MainActor (LedgerStore) async throws -> Void) {
        Task {
            do { try await session.save(action) } catch { issue = messageForLedgerError(error) }
        }
    }
}
