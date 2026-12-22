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
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return scopedEntries.filter { (showReversed || !$0.isReversed) && $0.matchesLedgerSearch(query) }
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
                    LazyVStack(spacing: FolioLayout.sectionGap) {
                        ForEach(days, id: \.self) { day in
                            LedgerDaySection(title: day, entries: sections[day] ?? [], hidden: hidden) { entry in
                                EntryRow(entry: entry, hidden: hidden) { select(entry) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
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
        let reserved = snapshot.savings.reservedFen(in: account.id)
        return FolioPlanSummary(
            title: "当前余额", amount: hidden ? "••••••" : Yuan.format(account.balanceFen),
            amountID: "account.currentBalance"
        ) {
            Text("\(account.kind.title) · \(account.openingDay) 开账")
                .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)

            if !hidden && account.heldFen > 0 {
                FolioAmountPair(
                    leftTitle: "冻结金额", leftValue: Yuan.format(account.heldFen), leftID: "account.held",
                    rightTitle: "可用于支付", rightValue: Yuan.format(account.availableToPayFen),
                    rightID: "account.available")
            }
            if !hidden && reserved > 0 {
                FolioDivider(inset: 0)
                Text("储蓄预留").font(FolioFont.headline)
                ForEach(snapshot.savings.goals) { goal in
                    if let amount = goal.positions[account.id], amount > 0 {
                        NavigationLink(value: LedgerDestination.savingsGoal(goal.id)) {
                            FolioLedgerLine(symbol: "target", tint: FolioTheme.accent, disclosure: true) {
                                Text(goal.draft.name).font(FolioFont.detail)
                            } value: {
                                FolioLedgerAmount(Yuan.format(amount)).font(FolioFont.amount)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("account.savings.\(goal.id)")
                    }
                }
                if reserved > account.availableToPayFen {
                    Label(
                        "可用余额还差 \(Yuan.format(reserved - account.availableToPayFen)) 才能覆盖储蓄预留，请核对转账或取出记录。",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
                    .privacySensitive().accessibilityIdentifier("account.savingsShortfall")
                } else {
                    Text("预留金额已包含在账户余额中。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            FundCenterLink(snapshot: snapshot, hidden: hidden, accountID: account.id)
            if let onRecord {
                Button(action: onRecord) {
                    Label("记一笔", systemImage: "plus")
                }
                .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                .accessibilityIdentifier("account.record")
            }
        }
    }
}

/// Net spending belongs to the original purchase day, even for a later refund.
struct LedgerTotals {
    let expenses: Int64?
    let income: Int64?

    init(_ entries: [LedgerEntry]) {
        expenses = try? entries.reduce(0) { try sumFen($0, $1.expenseFen) }
        income = try? entries.reduce(0) { try sumFen($0, $1.incomeFen) }
    }

    var net: Int64? {
        guard let expenses, let income else { return nil }
        return income - expenses
    }
}

struct LedgerDaySection<Row: View>: View {
    let title: String
    let entries: [LedgerEntry]
    let hidden: Bool
    @ViewBuilder let row: (LedgerEntry) -> Row

    private var summary: String {
        guard !hidden else { return "" }
        let totals = LedgerTotals(entries)
        return [("收入", totals.income), ("支出", totals.expenses)].compactMap { label, fen -> String? in
            guard let fen else { return "\(label)待核对" }
            return fen > 0 ? "\(label) \(Yuan.format(fen))" : nil
        }.joined(separator: "  ")
    }

    var body: some View {
        let subtotal = summary
        VStack(alignment: .leading, spacing: 8) {
            FolioSectionHeader(title) {
                if !subtotal.isEmpty {
                    FolioLedgerAmount(subtotal)
                        .font(FolioFont.caption.weight(.medium))
                        .foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .padding(.horizontal, 4)

            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { FolioDivider() }
                        row(entry)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, FolioLayout.cardInset)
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

    private var description: String {
        switch entry.kind {
        case .refund:
            return entry.originalExpenseID == nil ? "退款 · \(entry.accountName)" : "退款 · 已关联原单"
        case .transfer, .repayment, .loanDraw, .loanOut, .collection:
            if hidden, entry.financing != nil { return entry.accountName }
            return entry.subtitle
        case .expense, .income:
            if entry.isExpenseRecovery { return entry.subtitle }
            if entry.splitID != nil || entry.mergeName != nil {
                return [entry.mergeName, entry.subtitle].compactMap { $0 }.joined(separator: " · ")
            }
            let category = entry.memo == nil ? nil : entry.category
            return [category, entry.subtitle].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var body: some View {
        Button(action: select) {
            FolioLedgerLine(symbol: entry.categoryStyle.symbol, tint: entry.amountColor) {
                Text(hidden && entry.financing != nil ? entry.kind.title : entry.title)
                    .font(FolioFont.headline)
                    .foregroundStyle(entry.isReversed ? FolioTheme.secondaryText : FolioTheme.text)
                Text(description)
                    .font(FolioFont.caption)
                    .foregroundStyle(FolioTheme.secondaryText)
                if showTime {
                    Text(entry.localTimeLabel)
                        .font(FolioFont.caption)
                        .foregroundStyle(FolioTheme.secondaryText)
                        .monospacedDigit()
                }
            } value: {
                FolioLedgerAmount(entry.amount(hidden: hidden))
                    .font(FolioFont.amount)
                    .strikethrough(entry.isReversed)
                    .foregroundStyle(hidden ? FolioTheme.secondaryText : entry.amountColor)
                    .accessibilityLabel(hidden ? "金额已隐藏" : entry.amount(hidden: false))
                    .privacySensitive()
                if entry.isReversed {
                    Text("已撤销").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } else if entry.splitID != nil && !hidden {
                    FolioLedgerAmount("自付 \(Yuan.format(entry.expenseFen))")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        .privacySensitive()
                } else if entry.refundedFen > 0 && !hidden {
                    FolioLedgerAmount("已退 \(Yuan.format(entry.refundedFen))")
                        .font(FolioFont.caption).monospacedDigit()
                        .foregroundStyle(FolioTheme.refund)
                        .privacySensitive()
                } else if let note = entry.accountingNote {
                    Text(note).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(entry.isReversed ? "entry.reversed" : "entry.active")
        .contextMenu {
            Button("查看详情", systemImage: "doc.text.magnifyingglass", action: select)
            if !hidden, let onEdit {
                Button("编辑账单", systemImage: "pencil", action: onEdit)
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
    @State private var refunding: LedgerEntry?
    @State private var refundSaved = false
    private struct RuleRecord: Identifiable {
        let id: String
    }

    @State private var ruleRecord: RuleRecord?
    @State private var issue: String?
    @State private var request = UUID()

    private var canFullEdit: Bool { entry.canFullEdit(sources: sources) }
    private var canEditAny: Bool { canFullEdit || entry.canEditCategory }
    private var canRefund: Bool {
        !hidden && entry.kind == .expense && !entry.isReversed && !entry.historical
            && entry.recoverableRefundFen > 0 && entry.occurredAt <= Date()
            && snapshot.creditAccounts.contains { $0.id == entry.draft.accountID && $0.kind.isCredit }
            && !snapshot.fundItems.contains { $0.expenseID == entry.id && $0.isOpen }
    }

    private var accountLabel: String {
        switch entry.kind {
        case .expense: "扣款账户"
        case .income, .loanDraw, .collection: "收款账户"
        case .loanOut: "借出账户"
        case .transfer: "转出账户"
        case .repayment: "还款账户"
        case .refund: "退款账户"
        }
    }

    private var heading: some View {
        FolioCard(padding: FolioLayout.heroInset) {
            VStack(spacing: 10) {
                FolioIconBadge(symbol: entry.categoryStyle.symbol, color: entry.amountColor, size: 48)
                if let memo = entry.memo, entry.financing == nil || (!hidden && memo != entry.destinationName) {
                    Text(memo)
                        .font(FolioFont.headline)
                        .accessibilityLabel("备注，\(memo)")
                        .accessibilityAddTraits(.isHeader)
                }
                let amount = entry.amount(hidden: hidden)
                FolioLedgerAmount(amount)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .strikethrough(entry.isReversed)
                    .foregroundStyle(hidden ? FolioTheme.secondaryText : entry.amountColor)
                    .accessibilityLabel(hidden ? "金额已隐藏" : amount)
                Text(
                    [entry.isExpenseRecovery ? entry.title : entry.kind.title, entry.accountingNote]
                        .compactMap { $0 }.joined(separator: " · ")
                )
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
                if entry.isReversed {
                    Text("已撤销").font(FolioFont.headline).foregroundStyle(FolioTheme.secondaryText)
                }
                if entry.historical {
                    Text("开账前历史").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    heading

                    FolioCard {
                        VStack(spacing: 12) {
                            detailRow(accountLabel, value: entry.accountName)
                            if let name = entry.destinationName {
                                FolioDivider(inset: 0)
                                if let movement = entry.financing {
                                    detailRow(movement.kind.title, value: hidden ? "••••" : name)
                                } else {
                                    detailRow(entry.kind == .repayment ? "信用账户" : "转入账户", value: name)
                                }
                            }
                            if let movement = entry.financing, entry.kind == .repayment || entry.kind == .collection {
                                financingBreakdown(movement)
                            }
                            if let channel = entry.channel {
                                FolioDivider(inset: 0)
                                detailRow("支付渠道", value: channel)
                            }
                            if let merchant = entry.canonicalMerchant {
                                FolioDivider(inset: 0)
                                detailRow("商户", value: merchant)
                            }
                            if entry.kind == .expense || (entry.kind == .income && !entry.isExpenseRecovery) {
                                FolioDivider(inset: 0)
                                detailRow(entry.splitID == nil ? "分类" : "原分类", value: entry.category ?? "未分类")
                                if !hidden, entry.splitID == nil, let detail = entry.classification,
                                    detail.agentAssigned,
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
                            if !hidden, entry.kind == .expense, !entry.isReversed, entry.splitID == nil {
                                EntryProjectRow(entryID: entry.id, issue: $issue)
                            }
                            FolioDivider(inset: 0)
                            detailRow("交易时间", value: displayTime(entry.occurredAt))
                            if entry.refundedFen > 0 {
                                FolioDivider(inset: 0)
                                detailRow("已退款", value: hidden ? "••••" : Yuan.format(entry.refundedFen))
                            }
                            if entry.refundedFen > 0 || entry.splitID != nil {
                                FolioDivider(inset: 0)
                                detailRow("个人支出", value: hidden ? "••••" : Yuan.format(entry.expenseFen))
                            }
                            if BusinessDay.local(entry.occurredAt) != entry.businessDay {
                                FolioDivider(inset: 0)
                                detailRow("记账日期", value: entry.businessDay)
                            }
                            if let id = entry.originalExpenseID {
                                FolioDivider(inset: 0)
                                if let original = snapshot.entries.first(where: { $0.id == id }) {
                                    detailRow("关联原单", value: "\(original.title) · \(original.businessDay)")
                                } else {
                                    detailRow("关联原单", value: "已关联")
                                }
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

                    if !hidden && !entry.legacyOrigins.isEmpty {
                        FolioCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("历史账本来源").font(FolioFont.headline)
                                ForEach(entry.legacyOrigins, id: \.batchID) { origin in
                                    VStack(alignment: .leading, spacing: 5) {
                                        let action = origin.created ? "迁移新增" : "关联已有流水"
                                        Text("\(origin.provider.title) · 第 \(origin.sourceRow) 行 · \(action)")
                                        let labels = [origin.book, origin.account, origin.category, origin.project]
                                            .compactMap { $0 }
                                        if !labels.isEmpty { Text(labels.joined(separator: " · ")) }
                                        if let merchant = origin.merchant { Text(merchant) }
                                        if let memo = origin.memo, memo != origin.merchant { Text(memo) }
                                        if !origin.tags.isEmpty {
                                            Text(origin.tags.map { "#" + $0 }.joined(separator: " "))
                                        }
                                    }
                                    .font(FolioFont.caption)
                                    .foregroundStyle(FolioTheme.secondaryText)
                                }
                            }
                        }
                    }

                    if !sources.isEmpty {
                        FolioCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("账单来源").font(FolioFont.headline)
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

                    if !hidden && !entry.isReversed {
                        ExpenseDetailLink(entry: entry, snapshot: snapshot)
                    }
                    if let wish = entry.linkedWish {
                        FolioCard {
                            VStack(alignment: .leading, spacing: 8) {
                                detailRow("已实现心愿", value: wish.name)
                                Text("如需保留消费并恢复心愿攒钱，可在心愿详情中解除关联。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let link = entry.linkedIncome {
                        FolioCard {
                            VStack(alignment: .leading, spacing: 12) {
                                detailRow("已关联收入计划", value: link.name)
                                detailRow("原定到账日", value: link.dueOn)
                                Button("解除与收入计划的关联") { unlinking = true }
                                    .disabled(session.saving || hidden)
                                    .accessibilityIdentifier("detail.unlinkIncome")
                                    .confirmationDialog("解除收入关联？", isPresented: $unlinking, titleVisibility: .visible) {
                                        Button("确认解除") { unlink(link.id) }
                                        Button("取消", role: .cancel) {}
                                    } message: {
                                        Text("保留真实收入和账户余额，重新核对这期计划。")
                                    }
                            }
                        }
                    }

                    if let link = entry.linkedBill {
                        FolioCard {
                            VStack(alignment: .leading, spacing: 12) {
                                detailRow("已关联待付", value: link.name)
                                FolioDivider(inset: 0)
                                detailRow("计划付款日", value: link.dueOn)
                                FolioDivider(inset: 0)
                                if snapshot.fundItems.contains(where: {
                                    $0.billID == link.id && $0.events.contains { $0.transactionID == entry.id }
                                }) {
                                    Text("已随资金跟踪结清。撤销支出会恢复待结算状态。")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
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
                    }

                    if !hidden && entry.kind == .expense && !entry.isReversed && !entry.historical {
                        FundRefundSection(snapshot: snapshot, purchase: entry)
                    }

                    if canRefund {
                        Button {
                            refunding = entry
                        } label: {
                            Label("登记原路退款", systemImage: "arrow.uturn.left.circle")
                        }
                        .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                        .disabled(session.saving)
                        .accessibilityIdentifier("detail.refund")
                    }

                    if entry.refundedFen > 0 {
                        Text("这笔支出已有关联退款，如需撤销原消费请先撤销退款。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if entry.financedPlanID != nil {
                        Text("这笔消费已转为分期。如需撤销，请先撤销对应的分期。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if entry.kind == .expense && entry.statementID != nil {
                        Text("此笔消费已出账，如需调整请先在对应信用账单中核对。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if entry.hasExpenseArrangement {
                        Text("撤销前请先解除合并、拆分或回款关联。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if !entry.isReversed && entry.savingsLinkedFen == 0 {
                        Button(role: .destructive) {
                            confirming = true
                        } label: {
                            Label("撤销这笔账单", systemImage: "arrow.uturn.backward")
                                .font(FolioFont.headline)
                                .foregroundStyle(FolioTheme.danger)
                                .frame(maxWidth: .infinity, minHeight: FolioLayout.minActionHeight)
                                .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: FolioRadius.card, style: .continuous))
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
                .frame(maxWidth: FolioLayout.maxContentWidth)
                .padding(FolioLayout.pageInset)
                .frame(maxWidth: .infinity)
            }
            .folioCanvasBackground()
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $refunding, onDismiss: { if refundSaved { dismiss() } }) { purchase in
                AmountVisibilityGate {
                    CreditRefundForm(purchase: purchase) { refundSaved = true }
                }
            }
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

    @ViewBuilder private func financingBreakdown(_ movement: FinancingMovement) -> some View {
        FolioDivider(inset: 0)
        detailRow("本金", value: hidden ? "••••" : Yuan.format(movement.principalFen))
        if movement.interestFen > 0 {
            FolioDivider(inset: 0)
            detailRow("利息", value: hidden ? "••••" : Yuan.format(movement.interestFen))
        }
        if movement.feeFen > 0 {
            FolioDivider(inset: 0)
            detailRow("手续费", value: hidden ? "••••" : Yuan.format(movement.feeFen))
        }
        if !entry.isReversed && movement.costFen > 0 {
            FolioDivider(inset: 0)
            detailRow(
                entry.kind == .collection ? "计入收入" : "计入支出", value: hidden ? "••••" : Yuan.format(movement.costFen))
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .font(.body.weight(.medium))
                .foregroundStyle(FolioTheme.text)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            Text(label).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func displayTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    private func unlink(_ billID: String) {
        Task {
            do {
                try await session.save { store in
                    if entry.linkedIncome != nil {
                        try await store.unlinkIncome(id: billID, from: entry.id, requestID: request)
                    } else {
                        try await store.unlinkBill(id: billID, from: entry.id, requestID: request)
                    }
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

private struct CreditRefundForm: View {
    @Environment(LedgerSession.self) private var session
    let purchase: LedgerEntry
    let didSave: () -> Void
    @State private var value = ""
    @State private var date = Date()
    @State private var request = UUID()

    private var remaining: Int64 { purchase.recoverableRefundFen }
    private var amount: Int64 { Yuan.parse(value) ?? 0 }

    var body: some View {
        let valid = amount > 0 && amount <= remaining && date >= purchase.occurredAt && date <= Date()
        LedgerForm(title: "登记原路退款", canSave: valid, saveTitle: "登记退款") {
            Section {
                LabeledContent("退回原账户", value: purchase.accountName)
                PlanValueLine("剩余可退", amount: Yuan.format(remaining), emphasis: true)
                AmountInput(text: $value, id: "refund.amount").privacySensitive()
                Button("填入全部可退金额") { value = Yuan.input(remaining) }
                    .accessibilityIdentifier("refund.full")
            } footer: {
                if amount > remaining {
                    Text("退款不能超过剩余可退金额。").foregroundStyle(FolioTheme.danger)
                } else if Yuan.parse(value) == 0 {
                    Text("退款金额需大于零。").foregroundStyle(FolioTheme.danger)
                }
            }
            Section {
                DatePicker("退款时间", selection: $date, in: purchase.occurredAt...max(purchase.occurredAt, Date()))
                    .accessibilityIdentifier("refund.date")
            } footer: {
                Text("实际到账后再登记。退款冲减原消费日的支出和原账户欠款，超出欠款的部分留在原账户，不增加可用现金。")
            }
        } save: { store in
            guard case .ready(let latest) = session.state,
                let current = latest.entries.first(where: { $0.id == purchase.id }),
                !current.isReversed, current.refundedFen == purchase.refundedFen
            else { throw CreditError.staleSelection }
            try await store.refund(expenseID: purchase.id, amountFen: amount, requestID: request, date: date)
            didSave()
        }
    }
}
