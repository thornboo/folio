import SwiftUI

enum HistoryScope: Hashable {
    case all
    case account(String)
    case day(String)
}

struct HistoryView: View {
    let scope: HistoryScope
    let snapshot: LedgerSnapshot
    let hidden: Bool
    var onRecord: (() -> Void)? = nil
    let select: (LedgerEntry) -> Void
    @State private var search = ""
    @State private var showReversed = false

    private var title: String {
        switch scope {
        case .all: "全部账单"
        case .day: "今日账单"
        case .account(let id):
            snapshot.accounts.first { $0.id == id }?.name
                ?? snapshot.creditAccounts.first { $0.id == id }?.name ?? "账户账单"
        }
    }

    private var scopedEntries: [LedgerEntry] {
        snapshot.entries.filter { entry in
            switch scope {
            case .all: return true
            case .day(let day): return entry.businessDay == day
            case .account(let id): return entry.draft.accountID == id || entry.draft.destinationID == id
            }
        }
    }

    private var filtered: [LedgerEntry] {
        scopedEntries.filter { entry in
            if !showReversed && entry.isReversed { return false }
            let fields = [entry.title, entry.subtitle, entry.kind.title, entry.category ?? "", entry.channel ?? ""]
            return search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        let sections = Dictionary(grouping: filtered, by: \.businessDay)
        let days = sections.keys.sorted(by: >)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if case .account(let id) = scope, let account = snapshot.accounts.first(where: { $0.id == id }) {
                    accountSummaryCard(account)
                }

                if scopedEntries.contains(where: \.isReversed) {
                    HStack {
                        FolioChip(
                            title: showReversed ? "已包含撤销记录" : "显示已撤销记录",
                            symbol: "arrow.uturn.backward",
                            tint: .secondary,
                            selected: showReversed
                        ) {
                            withAnimation(.snappy(duration: 0.18)) { showReversed.toggle() }
                        }
                        .accessibilityIdentifier("history.showReversed")
                        Spacer()
                    }
                }

                if days.isEmpty {
                    FolioCard(padding: 28) {
                        VStack(spacing: 10) {
                            FolioIconBadge(
                                symbol: search.isEmpty ? "list.bullet.rectangle" : "magnifyingglass",
                                color: FolioTheme.accent,
                                size: 48
                            )
                            Text(search.isEmpty ? "还没有账单" : "没有找到「\(search)」")
                                .font(.headline)
                            Text(search.isEmpty ? "开账期初余额不会显示为收支流水。" : "尝试更换搜索关键词。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(days, id: \.self) { day in
                            let items = sections[day] ?? []
                            VStack(alignment: .leading, spacing: 8) {
                                Text(day)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                FolioCard(padding: 6, cornerRadius: 20) {
                                    VStack(spacing: 0) {
                                        ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                                            EntryRow(entry: entry, hidden: hidden) { select(entry) }
                                                .padding(.horizontal, 10)
                                            if index < items.count - 1 {
                                                FolioDivider(inset: 62)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜索备注、分类、账户或渠道")
    }

    private func accountSummaryCard(_ account: LedgerAccount) -> some View {
        let style = FolioCategoryStyle.forAccount(account.kind)
        return FolioCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    FolioIconBadge(symbol: style.symbol, color: style.color, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.kind.title).font(.caption).foregroundStyle(.secondary)
                        Text(hidden ? "••••••" : Yuan.format(account.balanceFen))
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .privacySensitive()
                    }
                    Spacer()
                    if let onRecord {
                        Button(action: onRecord) {
                            Label("记一笔", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FolioTheme.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(FolioTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("account.record")
                    }
                }
                Rectangle().fill(FolioTheme.border).frame(height: 1)
                LabeledContent("当前余额", value: hidden ? "••••" : Yuan.format(account.balanceFen))
                    .font(.subheadline)
                LabeledContent("开账日期", value: account.openingDay)
                    .font(.subheadline)
            }
        }
    }
}

struct EntryRow: View {
    let entry: LedgerEntry
    let hidden: Bool
    var showTime = false
    var onEdit: (() -> Void)? = nil
    let select: () -> Void

    var body: some View {
        let style = entry.categoryStyle
        Button(action: select) {
            HStack(spacing: 12) {
                FolioIconBadge(symbol: style.symbol, color: style.color, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(entry.isReversed ? .secondary : .primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if let category = entry.category, entry.memo != nil {
                            Text(category)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(style.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(style.color.opacity(0.11), in: Capsule())
                        }
                        Text(entry.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if showTime {
                        Text(entry.localTimeLabel)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(entry.amount(hidden: hidden))
                        .strikethrough(entry.isReversed)
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(entry.amountColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                        .privacySensitive()
                    if entry.isReversed {
                        Text("已撤销")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if entry.refundedFen > 0 && !hidden {
                        Text("退 \(Yuan.format(entry.refundedFen))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(FolioTheme.positive)
                    }
                }
                .layoutPriority(1)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(entry.isReversed ? "entry.reversed" : "entry.active")
        .contextMenu {
            Button {
                select()
            } label: {
                Label("查看详情", systemImage: "doc.text.magnifyingglass")
            }
            if !hidden, let onEdit {
                Button {
                    onEdit()
                } label: {
                    Label("编辑账单", systemImage: "pencil")
                }
            }
        }
    }
}

struct EntryDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(LedgerSession.self) private var session
    let entry: LedgerEntry
    let hidden: Bool
    let sources: [ImportEvidence]
    let snapshot: LedgerSnapshot
    let onOpenSavings: ((String?) -> Void)?
    var onEdit: ((Bool) -> Void)? = nil

    @State private var confirming = false
    @State private var unlinking = false
    private struct RuleRecord: Identifiable {
        let id: String
    }

    @State private var ruleRecord: RuleRecord?
    @State private var issue: String?
    @State private var request = UUID()

    private var canFullEdit: Bool { entry.canFullEdit(sources: sources) }
    private var canEditAny: Bool { canFullEdit || entry.canEditCategory }

    var body: some View {
        let style = entry.categoryStyle
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    FolioCard(padding: 22) {
                        VStack(spacing: 10) {
                            FolioIconBadge(symbol: style.symbol, color: style.color, size: 58, iconScale: 0.45)
                            Text(entry.amount(hidden: hidden))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .strikethrough(entry.isReversed)
                                .foregroundStyle(entry.amountColor)
                                .minimumScaleFactor(0.5)
                                .lineLimit(1)
                                .privacySensitive()
                            HStack(spacing: 6) {
                                Text(entry.isReversed ? "已撤销" : entry.kind.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(entry.isReversed ? .secondary : style.color)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        (entry.isReversed ? Color.secondary : style.color).opacity(0.12),
                                        in: Capsule()
                                    )
                                if entry.historical {
                                    Text("开账前历史")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(FolioTheme.cardSecondary, in: Capsule())
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    FolioCard(padding: 16) {
                        VStack(spacing: 12) {
                            detailRow(
                                entry.kind == .repayment ? "还款账户" : entry.kind == .transfer ? "转出账户" : "账户",
                                value: entry.accountName
                            )
                            if let name = entry.destinationName {
                                FolioDivider(inset: 0)
                                detailRow(entry.kind == .repayment ? "信用账户" : "转入账户", value: name)
                            }
                            if let channel = entry.channel {
                                FolioDivider(inset: 0)
                                detailRow("渠道", value: channel)
                            }
                            if entry.kind == .expense || entry.kind == .income {
                                FolioDivider(inset: 0)
                                detailRow("分类", value: entry.category ?? "未分类")
                                if !hidden, let detail = entry.classification, detail.agentAssigned,
                                    !detail.locked, let operationID = detail.operationID
                                {
                                    Button {
                                        ruleRecord = RuleRecord(id: operationID)
                                    } label: {
                                        HStack {
                                            Label("按规则自动分类", systemImage: "tag")
                                            Spacer()
                                            Text("查看记录")
                                            Image(systemName: "chevron.right").font(.caption.bold())
                                        }
                                        .font(.subheadline)
                                    }
                                    .accessibilityIdentifier("detail.rule")
                                }
                            }
                            FolioDivider(inset: 0)
                            detailRow("交易时间", value: displayTime(entry.occurredAt))
                            if entry.refundedFen > 0 {
                                FolioDivider(inset: 0)
                                detailRow("已退款", value: hidden ? "••••" : Yuan.format(entry.refundedFen))
                                FolioDivider(inset: 0)
                                detailRow("实际支出", value: hidden ? "••••" : Yuan.format(entry.amountFen - entry.refundedFen))
                            }
                            if BusinessDay.local(entry.occurredAt) != entry.businessDay {
                                FolioDivider(inset: 0)
                                detailRow("记账日期", value: entry.businessDay)
                            }
                            if let memo = entry.memo {
                                FolioDivider(inset: 0)
                                detailRow("备注", value: memo)
                            }
                            if let time = entry.reversedAt {
                                FolioDivider(inset: 0)
                                detailRow("撤销时间", value: displayTime(time))
                            }
                        }
                    }

                    if entry.kind == .transfer && !entry.isReversed && !entry.historical, let onOpenSavings {
                        SavingsTransferSection(
                            entry: entry, snapshot: snapshot, hidden: hidden, onOpenSavings: onOpenSavings)
                    }

                    if !sources.isEmpty {
                        FolioCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("账单来源").font(.subheadline.weight(.bold))
                                ForEach(sources) { source in
                                    SourceLinkRow(source: source, hidden: hidden) {
                                        Task {
                                            do {
                                                try await session.save { try await $0.unlinkImport(source, requestID: request) }
                                                dismiss()
                                            } catch { issue = messageForLedgerError(error) }
                                        }
                                    }
                                    .disabled(session.saving || hidden)
                                }
                            }
                        }
                    }

                    if let wish = entry.linkedWish {
                        FolioCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 8) {
                                detailRow("已实现心愿", value: wish.name)
                                Text("如需保留消费并恢复心愿攒钱，可在心愿详情中解除关联。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let link = entry.linkedBill {
                        FolioCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                detailRow("已关联待付", value: link.name)
                                FolioDivider(inset: 0)
                                detailRow("计划付款日", value: link.dueOn)
                                FolioDivider(inset: 0)
                                Button("解除与待付的关联") { unlinking = true }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(FolioTheme.accent)
                                    .accessibilityIdentifier("detail.unlink")
                                    .disabled(session.saving || hidden)
                                    .confirmationDialog("解除与待付的关联？", isPresented: $unlinking, titleVisibility: .visible) {
                                        Button("确认解除") { unlink(link.id) }
                                        Button("取消", role: .cancel) {}
                                    } message: {
                                        Text("保留这笔支出和账户余额，恢复计划中的待付款项。")
                                    }
                            }
                        }
                    }

                    if entry.refundedFen > 0 {
                        Text("这笔支出已有关联退款，如需撤销原消费请先撤销退款。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if entry.kind == .expense && entry.statementID != nil {
                        Text("此笔消费已出账，如需调整请先在对应信用账单中核对。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if !entry.isReversed && entry.savingsLinkedFen == 0 {
                        Button(role: .destructive) {
                            confirming = true
                        } label: {
                            Label("撤销这笔账单", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(FolioTheme.danger)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(FolioTheme.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail.undo")
                        .disabled(session.saving || hidden)
                        .confirmationDialog("撤销这笔账单？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认撤销", role: .destructive) { reverse() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            if let wish = entry.linkedWish {
                                Text("将恢复账户余额、心愿「\(wish.name)」和原有预留。")
                            } else {
                                Text("将自动恢复相关账户余额，仅影响本地账本。")
                            }
                        }
                    }
                }
                .padding(16)
            }
            .folioCanvasBackground()
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $ruleRecord) { record in
                AmountVisibilityGate {
                    AgentActionSheet(
                        personal: session, preferences: session.preferences,
                        importClassifications: [record.id], classificationTitle: "自动分类记录")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if let onEdit, canEditAny {
                        Button(canFullEdit ? "编辑" : "改分类") {
                            onEdit(canFullEdit)
                        }
                        .fontWeight(.semibold)
                        .disabled(session.saving || hidden)
                        .accessibilityIdentifier("detail.edit")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(session.saving)
                }
            }
            .alert("未能更新账单", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
    }

    private func detailRow(_ label: String, value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func displayTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    private func unlink(_ billID: String) {
        Task {
            do {
                try await session.save { store in
                    try await store.unlinkBill(id: billID, from: entry.id, requestID: request)
                }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }

    private func reverse() {
        Task {
            do {
                try await session.save { store in
                    try await store.reverse(transactionID: entry.id, requestID: request)
                }
                dismiss()
            } catch {
                issue = messageForLedgerError(error)
            }
        }
    }
}
