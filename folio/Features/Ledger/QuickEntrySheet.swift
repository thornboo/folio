import SwiftUI
import UIKit

/// Pure calculator engine operating in exact decimal strings (up to 2 decimal places) so amounts never suffer float drift.
struct AmountKeypadEngine: Equatable {
    private(set) var expression: String = ""

    init(restoring expression: String) {
        self.expression = expression
    }

    init(initialFen: Int64? = nil) {
        if let initialFen, initialFen > 0 {
            let formatted = Yuan.input(initialFen)
            if formatted.hasSuffix(".00") {
                expression = String(formatted.dropLast(3))
            } else if formatted.contains(".") && formatted.hasSuffix("0") {
                expression = String(formatted.dropLast())
            } else {
                expression = formatted
            }
        }
    }

    var hasOperator: Bool {
        expression.dropFirst().contains { $0 == "+" || $0 == "-" }
    }

    var evaluatedFen: Int64? {
        guard !expression.isEmpty else { return nil }
        let parts = tokenize(expression)
        guard !parts.isEmpty else { return nil }
        var total: Int64 = 0
        var sign: Int64 = 1
        var sawNumber = false
        for token in parts {
            if token == "+" {
                sign = 1
            } else if token == "-" {
                sign = -1
            } else {
                guard let fen = Yuan.parse(token) else { return nil }
                sawNumber = true
                let (next, overflow) = total.addingReportingOverflow(sign * fen)
                if overflow { return nil }
                total = next
            }
        }
        guard sawNumber, total > 0 else { return nil }
        return total
    }

    var displayValue: String {
        if expression.isEmpty { return "0.00" }
        if !hasOperator, let fen = Yuan.parse(expression) {
            if expression.contains(".") { return expression }
            return Yuan.input(fen).hasSuffix(".00") ? expression : expression
        }
        if let fen = evaluatedFen {
            return Yuan.input(fen)
        }
        return expression
    }

    mutating func tapDigit(_ digit: String) {
        let current = currentOperand
        if let dot = current.firstIndex(of: ".") {
            let decimals = current[current.index(after: dot)...].count
            if decimals >= 2 { return }
        }
        if current == "0" {
            expression.removeLast()
        }
        if current.count >= 9 { return }
        expression.append(digit)
    }

    mutating func tapDecimal() {
        let current = currentOperand
        if current.contains(".") { return }
        if current.isEmpty {
            expression.append("0.")
        } else {
            expression.append(".")
        }
    }

    mutating func tapOperator(_ op: Character) {
        guard !expression.isEmpty else { return }
        if let last = expression.last, last == "+" || last == "-" {
            expression.removeLast()
            expression.append(op)
            return
        }
        if expression.last == "." {
            expression.removeLast()
        }
        if hasOperator {
            evaluateInPlace()
        }
        guard !expression.isEmpty else { return }
        expression.append(op)
    }

    mutating func tapBackspace() {
        guard !expression.isEmpty else { return }
        expression.removeLast()
    }

    mutating func clear() {
        expression = ""
    }

    mutating func evaluateInPlace() {
        guard let fen = evaluatedFen else { return }
        let formatted = Yuan.input(fen)
        if formatted.hasSuffix(".00") {
            expression = String(formatted.dropLast(3))
        } else if formatted.contains(".") && formatted.hasSuffix("0") {
            expression = String(formatted.dropLast())
        } else {
            expression = formatted
        }
    }

    private var currentOperand: String {
        if let index = expression.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            return String(expression[expression.index(after: index)...])
        }
        return expression
    }

    private func tokenize(_ text: String) -> [String] {
        var result: [String] = []
        var buffer = ""
        for ch in text {
            if ch == "+" || ch == "-" {
                if !buffer.isEmpty {
                    result.append(buffer)
                    buffer = ""
                }
                result.append(String(ch))
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty { result.append(buffer) }
        return result
    }
}

struct QuickEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @AppStorage("maskAmounts") private var hidden = false

    let snapshot: LedgerSnapshot
    let editing: LedgerEntry?
    let fullEdit: Bool
    private let allowsDraft: Bool

    @State private var kind: EntryKind
    @State private var keypad: AmountKeypadEngine
    @State private var accountID: String
    @State private var destinationID: String
    @State private var category: String
    @State private var channel: String
    @State private var memo: String
    @State private var date: Date
    @State private var selectedBill: PlannedBill?
    @State private var pickingDate = false
    @State private var issue: String?
    @State private var request = UUID()
    @State private var draftBinding: UUID?
    @State private var pendingDraft: ManualEntryDraft?
    @State private var draftUnavailable = false
    @State private var submitting = false
    @FocusState private var editingMemo: Bool

    init(
        snapshot: LedgerSnapshot, initialAccountID: String? = nil, editing: LedgerEntry? = nil, fullEdit: Bool = true,
        spoken: SpokenExpense? = nil
    ) {
        self.snapshot = snapshot
        self.editing = editing
        self.fullEdit = fullEdit
        allowsDraft = editing == nil && spoken == nil
        if let editing {
            _kind = State(initialValue: editing.kind)
            _keypad = State(initialValue: AmountKeypadEngine(initialFen: editing.amountFen))
            _accountID = State(initialValue: editing.draft.accountID)
            _destinationID = State(
                initialValue: editing.draft.destinationID
                    ?? snapshot.accounts.first(where: { $0.id != editing.draft.accountID })?.id ?? "")
            _category = State(initialValue: editing.category ?? "")
            _channel = State(initialValue: editing.channel ?? "")
            _memo = State(initialValue: editing.memo ?? "")
            _date = State(initialValue: editing.occurredAt)
        } else {
            let chooseAccount = spoken != nil && snapshot.accounts.count + snapshot.creditAccounts.count > 1
            let source =
                chooseAccount
                ? "" : (initialAccountID ?? snapshot.accounts.first?.id ?? snapshot.creditAccounts.first?.id ?? "")
            _kind = State(initialValue: .expense)
            _keypad = State(initialValue: AmountKeypadEngine(initialFen: spoken?.amountFen))
            _accountID = State(initialValue: source)
            _destinationID = State(initialValue: snapshot.accounts.first(where: { $0.id != source })?.id ?? "")
            _category = State(initialValue: "")
            let payLater = snapshot.creditAccounts.first(where: { $0.id == source })?.kind == .payLater
            _channel = State(initialValue: spoken?.channel ?? (payLater ? "支付宝" : ""))
            _memo = State(initialValue: spoken?.memo ?? "")
            _date = State(initialValue: Date())
        }
    }

    private var accounts: [LedgerAccount] { snapshot.accounts }
    private var credits: [CreditAccount] { snapshot.creditAccounts }
    private var selectedCard: CreditAccount? { credits.first { $0.id == accountID } }
    private var amountFen: Int64? { keypad.evaluatedFen }
    private var isCategoryOnlyEdit: Bool { editing != nil && !fullEdit }

    private var matchingBills: [PlannedBill] {
        guard editing == nil, !hidden, kind == .expense, let fen = amountFen, fen > 0 else { return [] }
        return snapshot.plan.bills.filter { $0.amountFen == fen }
    }

    private var canSave: Bool {
        if isCategoryOnlyEdit { return true }
        guard let fen = amountFen, fen > 0, !accountID.isEmpty else { return false }
        if kind == .expense { return true }
        guard accounts.contains(where: { $0.id == accountID }) else { return false }
        return kind != .transfer || (accountID != destinationID && accounts.contains(where: { $0.id == destinationID }))
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @ScaledMetric(relativeTo: .largeTitle) private var amountSize: CGFloat = 38

    private var editor: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if draftUnavailable {
                    Text("当前内容未暂存，退出前请完成记账。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
                if isCategoryOnlyEdit {
                    categoryOnlyBody
                } else {
                    fullEditorBody
                }
            }
            .background(FolioTheme.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if let workspace = draftWorkspace { currentDraft?.remove(in: workspace) }
                        draftBinding = nil
                        dismiss()
                    }
                    .disabled(session.saving)
                    .accessibilityIdentifier("entry.cancel")
                }
                ToolbarItem(placement: .principal) {
                    if isCategoryOnlyEdit {
                        Text("修改分类").font(.headline)
                    } else if !accounts.isEmpty {
                        Picker("交易类型", selection: Binding(get: { kind }, set: { selectKind($0) })) {
                            ForEach([EntryKind.expense, .income, .transfer], id: \.self) {
                                Text($0.title).tag($0)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                    } else {
                        Text(editing == nil ? "信用消费" : "编辑账单").font(.headline)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCategoryOnlyEdit {
                        Button("保存") { submit() }
                            .fontWeight(.semibold)
                            .disabled(session.saving)
                            .accessibilityIdentifier("editor.save")
                    } else {
                        Button {
                            editingMemo = false
                            pickingDate = true
                        } label: {
                            Text(dateBadgeLabel)
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityIdentifier("entry.dateButton")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Button("完成") { editingMemo = false }
                    Spacer()
                    if !isCategoryOnlyEdit {
                        Button(editing == nil ? "保存" : "更新") {
                            editingMemo = false
                            if keypad.hasOperator { keypad.evaluateInPlace() }
                            submit()
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(canSave ? FolioTheme.accent : FolioTheme.secondaryText)
                        .disabled(!canSave || session.saving)
                        .accessibilityIdentifier("entry.keyboardSave")
                    }
                }
            }
            .sheet(isPresented: $pickingDate) {
                NavigationStack {
                    ScrollView {
                        VStack(spacing: 16) {
                            HStack(spacing: 10) {
                                FolioChip(title: "今天", selected: Calendar.current.isDateInToday(date)) {
                                    date = Date()
                                }
                                FolioChip(title: "昨天", selected: Calendar.current.isDateInYesterday(date)) {
                                    if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) {
                                        date = yesterday
                                    }
                                }
                                Spacer()
                            }

                            FolioCard(padding: 12, cornerRadius: 20) {
                                DatePicker("选择时间", selection: $date, in: ...Date())
                                    .datePickerStyle(.graphical)
                                    .labelsHidden()
                                    .frame(maxWidth: .infinity)
                                    .accessibilityIdentifier("entry.date")
                            }
                        }
                        .padding(16)
                    }
                    .folioCanvasBackground()
                    .navigationTitle("选择时间")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { pickingDate = false }
                                .fontWeight(.semibold)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .alert("未能保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
    }

    var body: some View {
        editor
            .disabled(submitting)
            .interactiveDismissDisabled(session.saving || submitting)
            .onAppear {
                guard draftBinding == nil, let workspace = draftWorkspace, case .ready(let current) = session.state
                else { return }
                draftBinding = workspace.binding
                pendingDraft = ManualEntryDraft.pending(in: workspace, snapshot: current)
            }
            .onChange(of: currentDraft) { _, draft in
                guard !submitting, pendingDraft == nil, let draft, let workspace = draftWorkspace else { return }
                draftUnavailable = (try? draft.persist(in: workspace)) != true
            }
            .alert(
                "继续上次记账？",
                isPresented: Binding(get: { pendingDraft != nil }, set: { if !$0 { pendingDraft = nil } }),
                presenting: pendingDraft
            ) { draft in
                if draft.canResume(in: snapshot) {
                    Button("继续填写") { resume(draft) }
                }
                Button("丢弃草稿", role: .destructive) {
                    if let workspace = draftWorkspace { draft.remove(in: workspace) }
                }
                Button("稍后", role: .cancel) { dismiss() }
            } message: { draft in
                if draft.canResume(in: snapshot) {
                    Text("上次的内容已保存在本机。请核对金额、账户和待付关联，确认保存后才会入账。")
                } else {
                    Text("原待付已结清或发生变化。请先核对账单，避免重复记账。")
                }
            }
    }

    private func selectKind(_ value: EntryKind) {
        guard kind != value else { return }
        kind = value
        editingMemo = false
        selectedBill = nil
        category = ""
        if kind != .expense, selectedCard != nil { accountID = accounts.first?.id ?? "" }
        if kind == .transfer && accountID == destinationID {
            destinationID = accounts.first(where: { $0.id != accountID })?.id ?? ""
        }
    }

    private var draftWorkspace: AgentWorkspace? {
        guard allowsDraft, !hidden, let workspace = session.manualDraftWorkspace,
            draftBinding == nil || draftBinding == workspace.binding
        else { return nil }
        return workspace
    }

    private var currentDraft: ManualEntryDraft? {
        guard let draftBinding else { return nil }
        return ManualEntryDraft(
            binding: draftBinding, request: request, kind: kind.rawValue, expression: keypad.expression,
            accountID: accountID, destinationID: destinationID, category: category, channel: channel,
            memo: memo, date: date, bill: selectedBill)
    }

    private func resume(_ draft: ManualEntryDraft) {
        guard let workspace = draftWorkspace, workspace.binding == draft.binding,
            let type = EntryKind(rawValue: draft.kind)
        else { return }
        request = draft.request
        kind = type
        keypad = AmountKeypadEngine(restoring: draft.expression)
        let cash = accounts.contains { $0.id == draft.accountID }
        let credit = type == .expense && credits.contains { $0.id == draft.accountID }
        accountID = cash || credit ? draft.accountID : ""
        destinationID = draft.destinationID
        category = draft.category
        channel = draft.channel
        memo = draft.memo
        date = draft.date
        // Keep the original occurrence until SQLite verifies it under the write lock.
        selectedBill = draft.bill
    }

    // MARK: - Category-only edits keep the posted amount and account read-only.

    private var categoryOnlyBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let editing {
                    FolioCard(padding: 0) {
                        let name = category == editing.category ? editing.primaryCategory : category
                        let style = FolioCategoryStyle.forCategory(name, kind: kind, title: memo)
                        FolioLedgerLine(symbol: style.symbol, tint: editing.amountColor) {
                            Text(editing.title).font(FolioFont.headline)
                            Text(editing.subtitle).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        } value: {
                            FolioLedgerAmount(editing.amount(hidden: hidden))
                                .font(FolioFont.amount).foregroundStyle(editing.amountColor).privacySensitive()
                        }
                        .padding(.horizontal, FolioLayout.cardInset)
                    }
                }
                FolioSectionHeader("选择分类", subtitle: category.isEmpty ? "未分类" : category)
                categoryCard
                Text("这笔账单只能调整分类，金额和账户保持不变。")
                    .font(FolioFont.detail)
                    .foregroundStyle(FolioTheme.secondaryText)
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(FolioLayout.pageInset)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Entry

    @ViewBuilder private var fullEditorBody: some View {
        if heightClass == .compact {
            HStack(spacing: 0) {
                fields
                if !editingMemo { keypadPanel }
            }
        } else {
            VStack(spacing: 0) {
                fields
                if !editingMemo { keypadPanel }
            }
        }
    }

    private var fields: some View {
        ScrollView {
            VStack(spacing: FolioLayout.rowGap) {
                FolioCard(padding: 0) {
                    VStack(spacing: 0) {
                        amountField
                        FolioDivider(inset: 0)
                        if kind == .transfer {
                            transferFields
                        } else {
                            accountField
                        }
                        FolioDivider(inset: 0)
                        channelMenu
                        FolioDivider(inset: 0)
                        memoField
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                    .padding(.vertical, 6)
                }
                if !matchingBills.isEmpty { billMatchCard }
                if kind != .transfer { categoryCard }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, FolioLayout.pageInset)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var amountField: some View {
        let expression = keypad.expression
        let value = expression.isEmpty ? "0.00" : expression
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(kind.title)金额")
                    .font(FolioFont.caption.weight(.medium))
                    .foregroundStyle(FolioTheme.secondaryText)
                Spacer(minLength: 4)
                if keypad.hasOperator {
                    if let fen = amountFen {
                        Text("= \(Yuan.format(fen))")
                            .font(FolioFont.detail.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(FolioTheme.accent)
                    } else {
                        Text("结果需大于 0").font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("¥").font(.system(.title, design: .rounded, weight: .bold))
                    .accessibilityHidden(true)
                Text(value)
                    .font(.system(size: amountSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.34)
                    .accessibilityIdentifier("entry.amount")
            }
            .foregroundStyle(expression.isEmpty ? FolioTheme.secondaryText : FolioTheme.text)
        }
        .privacySensitive()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { editingMemo = false }
    }

    private var memoField: some View {
        HStack(spacing: 12) {
            Text("备注")
                .frame(minWidth: 64, alignment: .leading)
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
            TextField("商户或用途（选填）", text: $memo)
                .font(.body)
                .multilineTextAlignment(.trailing)
                .focused($editingMemo)
                .submitLabel(.done)
                .onSubmit { editingMemo = false }
                .accessibilityLabel("备注")
                .accessibilityIdentifier("entry.memo")
        }
        .frame(minHeight: FolioLayout.minHit)
        .contentShape(Rectangle())
        .onTapGesture { editingMemo = true }
    }

    private var channelMenu: some View {
        Menu {
            Button("不指定渠道") { channel = "" }
            Divider()
            ForEach(["支付宝", "微信支付", "云闪付", "银行", "现金", "其他"], id: \.self) { option in
                Button { channel = option } label: {
                    if channel == option {
                        Label(option, systemImage: "checkmark")
                    } else {
                        Text(option)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(kind == .income ? "收款渠道" : "支付渠道")
                    .font(FolioFont.detail)
                    .foregroundStyle(FolioTheme.secondaryText)
                Spacer(minLength: 4)
                Text(channel.isEmpty ? "未指定" : channel)
                    .font(.body.weight(.medium))
                    .foregroundStyle(channel.isEmpty ? FolioTheme.secondaryText : FolioTheme.text)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(FolioTheme.secondaryText)
            }
            .frame(minHeight: FolioLayout.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("entry.channel")
    }

    private var categoryCard: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 4)
        return FolioCard(padding: 10) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(kind.categories, id: \.self) { name in
                    let selected = category == name
                    let style = FolioCategoryStyle.forCategory(name, kind: kind)
                    Button {
                        editingMemo = false
                        UISelectionFeedbackGenerator().selectionChanged()
                        category = selected ? "" : name
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: style.symbol)
                                .font(.body.weight(.medium))
                                .foregroundStyle(selected ? FolioTheme.onAction : FolioTheme.text)
                                .frame(minWidth: 34, minHeight: 34)
                                .background(selected ? FolioTheme.actionFill : FolioTheme.cardSecondary, in: Circle())
                                .overlay(alignment: .topTrailing) {
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(FolioTheme.accent)
                                            .background(FolioTheme.card, in: Circle())
                                            .offset(x: 4, y: -2)
                                    }
                                }
                            Text(name)
                                .font(FolioFont.caption.weight(selected ? .bold : .medium))
                                .foregroundStyle(selected ? FolioTheme.accent : FolioTheme.text)
                        }
                        .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("entry.category.\(name)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var transferFields: some View {
        if accounts.count < 2 {
            Label("转账需要两个现金账户，可到「资产」中添加。", systemImage: "info.circle")
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
                .padding(.vertical, 12)
        } else {
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    transferPicker(title: "转出账户", selection: $accountID, excluding: nil, id: "entry.account")
                    FolioDivider(inset: 0)
                    transferPicker(title: "转入账户", selection: $destinationID, excluding: accountID, id: "entry.destination")
                }
                Button {
                    editingMemo = false
                    let source = accountID
                    accountID = destinationID
                    destinationID = source
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.body.weight(.medium))
                        .foregroundStyle(FolioTheme.onAccentSoft)
                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                        .background(FolioTheme.accentSoft, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("互换转出和转入账户")
                .accessibilityIdentifier("entry.swap")
            }
        }
    }

    private func transferPicker(title: String, selection: Binding<String>, excluding: String?, id: String) -> some View {
        let options = accounts.filter { $0.id != excluding }
        let selectedName = options.first(where: { $0.id == selection.wrappedValue })?.name ?? "请选择"
        return Menu {
            ForEach(options) { item in
                Button(item.name) {
                    selection.wrappedValue = item.id
                    if excluding == nil && destinationID == item.id {
                        destinationID = accounts.first(where: { $0.id != item.id })?.id ?? ""
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                Spacer(minLength: 4)
                Text(selectedName).font(.body.weight(.medium))
                    .foregroundStyle(FolioTheme.text)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.footnote)
                    .foregroundStyle(FolioTheme.secondaryText)
            }
            .frame(minHeight: FolioLayout.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var accountField: some View {
        let title = Text(kind == .expense ? "扣款账户" : "收款账户")
            .font(FolioFont.detail)
            .foregroundStyle(FolioTheme.secondaryText)
        return VStack(alignment: .leading, spacing: 4) {
            if typeSize.isAccessibilitySize {
                title
                accountChoices
            } else {
                HStack(spacing: 12) {
                    title.fixedSize()
                    accountChoices
                }
            }
            if accountID.isEmpty {
                Text(kind == .expense ? "请选择实际扣款账户" : "请选择收款账户")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
            }
        }
        .padding(.vertical, 4)
    }

    private var accountChoices: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(accounts) { account in
                        accountChoice(account.id, account.name, account.kind)
                    }
                    if kind == .expense {
                        ForEach(credits) { card in
                            accountChoice(card.id, card.name, card.kind)
                        }
                    }
                }
            }
            .onAppear {
                if !accountID.isEmpty { proxy.scrollTo(accountID, anchor: .center) }
            }
            .onChange(of: accountID) { proxy.scrollTo(accountID, anchor: .center) }
        }
    }

    private func accountChoice(_ id: String, _ name: String, _ type: AccountKind) -> some View {
        let selected = accountID == id
        return FolioChip(
            title: name, symbol: selected ? "checkmark" : FolioCategoryStyle.forAccount(type).symbol,
            tint: FolioTheme.secondaryText, selected: selected
        ) { selectAccount(id) }
        .accessibilityIdentifier("entry.account.\(name)")
        .id(id)
    }

    private func selectAccount(_ newID: String) {
        editingMemo = false
        UISelectionFeedbackGenerator().selectionChanged()
        let old = accountID
        accountID = newID
        if destinationID == newID {
            destinationID =
                accounts.first(where: { $0.id == old })?.id
                ?? accounts.first(where: { $0.id != newID })?.id ?? ""
        }
        if selectedCard?.kind == .payLater && channel.isEmpty {
            channel = "支付宝"
        } else if credits.first(where: { $0.id == old })?.kind == .payLater && channel == "支付宝" {
            channel = ""
        }
    }

    private var billMatchCard: some View {
        FolioCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("金额相同，是否一并结清待付？")
                    .font(FolioFont.detail.weight(.semibold))
                    .foregroundStyle(FolioTheme.text)
                ForEach(matchingBills) { bill in
                    let active = selectedBill?.id == bill.id
                    Button {
                        editingMemo = false
                        selectedBill = active ? nil : bill
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(active ? FolioTheme.accent : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("结清「\(bill.name)」").font(.subheadline.weight(.medium))
                                Text(
                                    [bill.dueOn, accounts.first { $0.id == bill.accountID }?.name]
                                        .compactMap { $0 }.joined(separator: " · ")
                                )
                                .font(.caption).foregroundStyle(FolioTheme.secondaryText)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("entry.bill.\(bill.name)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
    }

    // MARK: - Custom Calculator Keypad

    private var keypadPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                keyButton("7")
                keyButton("8")
                keyButton("9")
                actionKey(symbol: "delete.left.fill", label: "退格", id: "key.delete") {
                    keypad.tapBackspace()
                    selectedBill = nil
                }
            }
            HStack(spacing: 8) {
                keyButton("4")
                keyButton("5")
                keyButton("6")
                operatorKey("+", id: "key.plus")
            }
            HStack(spacing: 8) {
                keyButton("1")
                keyButton("2")
                keyButton("3")
                operatorKey("-", display: "−", id: "key.minus")
            }
            HStack(spacing: 8) {
                keyButton(".", id: "key.dot") {
                    keypad.tapDecimal()
                    selectedBill = nil
                }
                keyButton("0")
                actionKey(text: "清空", label: "清空", id: "key.clear") {
                    keypad.clear()
                    selectedBill = nil
                }
                primaryKey
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: FolioLayout.maxContentWidth)
        .padding(.horizontal, FolioLayout.pageInset)
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(
            FolioTheme.card
                .overlay(alignment: .top) { Rectangle().fill(FolioTheme.border).frame(height: 1) }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func keyButton(_ title: String, id: String? = nil, action: (() -> Void)? = nil) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if let action {
                action()
            } else {
                keypad.tapDigit(title)
                selectedBill = nil
            }
        } label: {
            Text(title)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(FolioTheme.text)
                .frame(maxWidth: .infinity)
                .frame(minHeight: heightClass == .compact ? FolioLayout.minHit : 50)
                .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id ?? "key.\(title)")
    }

    private func operatorKey(_ op: Character, display: String? = nil, id: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            keypad.tapOperator(op)
            selectedBill = nil
        } label: {
            Text(display ?? String(op))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(FolioTheme.onAccentSoft)
                .frame(maxWidth: .infinity)
                .frame(minHeight: heightClass == .compact ? FolioLayout.minHit : 50)
                .background(FolioTheme.accentSoft, in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func actionKey(
        symbol: String? = nil, text: String? = nil, label: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                } else if let text {
                    Text(text).font(.subheadline.weight(.semibold))
                }
            }
            .foregroundStyle(FolioTheme.secondaryText)
            .frame(maxWidth: .infinity)
            .frame(minHeight: heightClass == .compact ? FolioLayout.minHit : 50)
            .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var primaryKey: some View {
        let evaluating = keypad.hasOperator
        let enabled = !session.saving && (evaluating ? amountFen != nil : canSave)
        return Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if evaluating {
                keypad.evaluateInPlace()
            } else {
                submit()
            }
        } label: {
            Group {
                if session.saving {
                    ProgressView().tint(FolioTheme.onAction)
                } else {
                    Text(evaluating ? "=" : (editing == nil ? "保存" : "更新"))
                        .font(.system(size: evaluating ? 24 : 17, weight: .bold, design: .rounded))
                }
            }
            .foregroundStyle(enabled || session.saving ? FolioTheme.onAction : FolioTheme.secondaryText)
            .frame(maxWidth: .infinity)
            .frame(minHeight: heightClass == .compact ? FolioLayout.minHit : 50)
            .background(
                RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous)
                    .fill(enabled || session.saving ? FolioTheme.actionFill : FolioTheme.cardSecondary)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(evaluating ? "key.equals" : "editor.save")
    }

    private var dateBadgeLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
    }

    private func submit() {
        guard canSave, !session.saving, !submitting, pendingDraft == nil else { return }
        let draft: EntryDraft
        if let editing, isCategoryOnlyEdit {
            draft = EntryDraft(
                kind: editing.kind, amountFen: editing.amountFen, accountID: editing.draft.accountID,
                destinationID: editing.draft.destinationID, channel: editing.channel,
                memo: editing.memo, category: category)
        } else {
            guard let fen = amountFen, fen > 0 else { return }
            draft = EntryDraft(
                kind: kind, amountFen: fen, accountID: accountID,
                destinationID: kind == .transfer ? destinationID : nil,
                channel: channel, memo: memo, category: kind == .transfer ? nil : category)
        }
        let checkpoint = currentDraft
        if let workspace = draftWorkspace, let checkpoint {
            draftUnavailable = (try? checkpoint.persist(in: workspace)) != true
        }
        let ledger = session.ledgerIdentity
        submitting = true
        Task { [request, date, selectedBill] in
            do {
                guard ledger == session.ledgerIdentity,
                    checkpoint == nil || checkpoint?.binding == draftWorkspace?.binding
                else { throw ImportError.stale }
                try await session.save { store in
                    if let editing {
                        try await store.updateEntry(id: editing.id, to: draft, date: date, requestID: request)
                    } else {
                        try await store.record(draft, requestID: request, date: date, settling: selectedBill)
                    }
                }
                if let workspace = draftWorkspace { checkpoint?.remove(in: workspace) }
                draftBinding = nil
                dismiss()
            } catch {
                submitting = false
                issue = messageForLedgerError(error)
            }
        }
    }
}
