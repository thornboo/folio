import SwiftUI
import UIKit

/// Pure calculator engine operating in exact decimal strings (up to 2 decimal places) so amounts never suffer float drift.
struct AmountKeypadEngine: Equatable {
    private(set) var expression: String = ""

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
    @FocusState private var editingMemo: Bool

    init(
        snapshot: LedgerSnapshot, initialAccountID: String? = nil, editing: LedgerEntry? = nil, fullEdit: Bool = true,
        spoken: SpokenExpense? = nil
    ) {
        self.snapshot = snapshot
        self.editing = editing
        self.fullEdit = fullEdit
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

    private var accentColor: Color {
        switch kind {
        case .income: FolioTheme.positive
        case .transfer: Color(red: 0.24, green: 0.48, blue: 0.96)
        default: FolioTheme.accent
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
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
                    Button("取消") { dismiss() }
                        .disabled(session.saving)
                        .accessibilityIdentifier("entry.cancel")
                }
                ToolbarItem(placement: .principal) {
                    if isCategoryOnlyEdit {
                        Text("修改分类").font(.headline)
                    } else if !accounts.isEmpty {
                        Picker("交易类型", selection: $kind) {
                            ForEach([EntryKind.expense, .income, .transfer], id: \.self) {
                                Text($0.title).tag($0)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                        .onChange(of: kind) {
                            editingMemo = false
                            selectedBill = nil
                            category = ""
                            if kind != .expense, selectedCard != nil {
                                accountID = accounts.first?.id ?? ""
                            }
                        }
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
                        .foregroundStyle(canSave ? accentColor : .secondary)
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
        .interactiveDismissDisabled(session.saving)
    }

    // MARK: - Category Only Mode (for billed/imported/linked entries)

    private var categoryOnlyBody: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let editing {
                    FolioCard {
                        HStack(spacing: 12) {
                            let name = category == editing.category ? editing.primaryCategory : category
                            let style = FolioCategoryStyle.forCategory(name, kind: kind, title: memo)
                            FolioIconBadge(symbol: style.symbol, color: style.color, size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(editing.title).font(.headline)
                                Text(editing.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(editing.amount(hidden: hidden))
                                .font(.system(.title3, design: .rounded, weight: .bold))
                                .monospacedDigit()
                        }
                    }
                }
                FolioCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("选择分类").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        categoryGrid
                    }
                }
                Text("此账单已关联账单周期、心愿或导入记录，当前仅支持调整分类。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
            }
            .padding(16)
        }
    }

    // MARK: - Full Quick Entry Mode

    private var fullEditorBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    amountAndMemoCard
                    if kind == .transfer {
                        transferCard
                    } else {
                        categoryCard
                    }
                    accountStrip
                    if !matchingBills.isEmpty {
                        billMatchCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)

            if !editingMemo {
                keypadPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: editingMemo)
    }

    private var amountAndMemoCard: some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("¥")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(accentColor.opacity(0.8))
                    Text(keypad.expression.isEmpty ? "0.00" : keypad.expression)
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(keypad.expression.isEmpty ? Color.secondary.opacity(0.45) : accentColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .accessibilityIdentifier("entry.amount")
                    Spacer()
                    if keypad.hasOperator, let fen = amountFen {
                        Text("= \(Yuan.format(fen))")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { editingMemo = false }

                Rectangle().fill(FolioTheme.border).frame(height: 1)

                HStack(spacing: 10) {
                    Image(systemName: "pencil.line")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("写点备注（如：瑞幸咖啡、打车）", text: $memo)
                        .font(.subheadline)
                        .focused($editingMemo)
                        .submitLabel(.done)
                        .onSubmit { editingMemo = false }
                        .accessibilityIdentifier("entry.memo")
                    channelMenu
                }
            }
        }
    }

    private var channelMenu: some View {
        Menu {
            Button("不指定渠道") { channel = "" }
            Divider()
            ForEach(["支付宝", "微信支付", "云闪付", "银行", "现金", "其他"], id: \.self) { option in
                Button {
                    channel = option
                } label: {
                    if channel == option {
                        Label(option, systemImage: "checkmark")
                    } else {
                        Text(option)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(channel.isEmpty ? "渠道" : channel)
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(channel.isEmpty ? Color.secondary : accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(channel.isEmpty ? FolioTheme.cardSecondary : accentColor.opacity(0.12))
            )
        }
        .accessibilityIdentifier("entry.channel")
    }

    private var categoryCard: some View {
        FolioCard(padding: 14) {
            categoryGrid
        }
    }

    private var categoryGrid: some View {
        let items = kind.categories
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(items, id: \.self) { name in
                let isSelected = category == name
                let style = FolioCategoryStyle.forCategory(name, kind: kind)
                Button {
                    editingMemo = false
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.snappy(duration: 0.18)) {
                        category = isSelected ? "" : name
                    }
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(isSelected ? style.color : style.color.opacity(0.13))
                                .frame(width: 44, height: 44)
                            Image(systemName: style.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : style.color)
                        }
                        .scaleEffect(isSelected ? 1.06 : 1.0)
                        Text(name)
                            .font(.caption.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? style.color : .primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("entry.category.\(name)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var transferCard: some View {
        FolioCard(padding: 16) {
            if accounts.count < 2 {
                Label("至少需要两个现金账户才能转账，请先在「资产」中添加账户。", systemImage: "info.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    transferPicker(title: "转出", selection: $accountID, excluding: nil, id: "entry.account")
                    Button {
                        editingMemo = false
                        let prev = accountID
                        accountID = destinationID
                        destinationID = prev
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(accentColor)
                            .frame(width: 36, height: 36)
                            .background(accentColor.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("互换转出和转入账户")
                    transferPicker(
                        title: "转入", selection: $destinationID, excluding: accountID, id: "entry.destination")
                }
            }
        }
    }

    private func transferPicker(title: String, selection: Binding<String>, excluding: String?, id: String) -> some View
    {
        let options = accounts.filter { $0.id != excluding }
        let selectedName = accounts.first(where: { $0.id == selection.wrappedValue })?.name ?? "请选择"
        return Menu {
            ForEach(options) { item in
                Button {
                    selection.wrappedValue = item.id
                    if excluding == nil && destinationID == item.id {
                        destinationID = accounts.first(where: { $0.id != item.id })?.id ?? ""
                    }
                } label: {
                    Text(item.name)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(selectedName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var accountStrip: some View {
        if kind != .transfer {
            VStack(alignment: .leading, spacing: 8) {
                if accountID.isEmpty {
                    Text(kind == .expense ? "请选择实际扣款账户" : "请选择收款账户")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(accounts) { account in
                            let style = FolioCategoryStyle.forAccount(account.kind)
                            FolioChip(
                                title: account.name, symbol: style.symbol, tint: style.color,
                                selected: accountID == account.id
                            ) {
                                selectAccount(account.id)
                            }
                            .accessibilityIdentifier("entry.account.\(account.name)")
                        }
                        if kind == .expense {
                            ForEach(credits) { card in
                                let style = FolioCategoryStyle.forAccount(card.kind)
                                FolioChip(
                                    title: card.name, symbol: style.symbol, tint: style.color,
                                    selected: accountID == card.id
                                ) {
                                    selectAccount(card.id)
                                }
                                .accessibilityIdentifier("entry.account.\(card.name)")
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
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
                Text("检测到同额待付，是否顺便结清？")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                                .font(.caption).foregroundStyle(.secondary)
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
        .padding(.horizontal, 14)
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
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                .foregroundStyle(accentColor)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var primaryKey: some View {
        let evaluating = keypad.hasOperator
        let enabled = evaluating ? (amountFen != nil) : (canSave && !session.saving)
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
                    ProgressView().tint(.white)
                } else {
                    Text(evaluating ? "=" : (editing == nil ? "保存" : "更新"))
                        .font(.system(size: evaluating ? 24 : 17, weight: .bold, design: .rounded))
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(enabled ? accentColor : accentColor.opacity(0.35))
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
        guard canSave, !session.saving else { return }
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
        Task {
            do {
                try await session.save { store in
                    if let editing {
                        try await store.updateEntry(id: editing.id, to: draft, date: date, requestID: request)
                    } else {
                        try await store.record(draft, requestID: request, date: date, settling: selectedBill)
                    }
                }
                dismiss()
            } catch {
                issue = messageForLedgerError(error)
            }
        }
    }
}
