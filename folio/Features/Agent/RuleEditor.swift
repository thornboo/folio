import SwiftUI

struct RuleEditorRequest: Identifiable {
    let id = UUID()
    let book: RuleBook
    let previous: RuleVersion?
    var suggestion: RuleSuggestion?
}

struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(LedgerSession.self) private var ledger
    let request: RuleEditorRequest
    @State private var source: RuleSource?
    @State private var categoryID: String
    @State private var single: String
    @State private var monthly: String
    @State private var days: Int
    @State private var sentence = ""
    @State private var message: String?
    @State private var plan: RulePreview?
    @State private var preparing = false
    @State private var saving = false
    @State private var stale = false
    @FocusState private var editing: Field?

    private enum Field { case sentence, single, monthly }

    init(request: RuleEditorRequest) {
        self.request = request
        let book = request.book
        let old = request.previous
        let proposed = request.suggestion
        _source = State(
            initialValue: old?.source ?? proposed?.source ?? (book.sources.count == 1 ? book.sources.first : nil))
        let previous = old.flatMap { book.categories.contains($0.category) ? $0.category.id : nil }
        _categoryID = State(
            initialValue: previous ?? proposed?.category.id ?? (book.categories.count == 1 ? book.categories[0].id : "")
        )
        _single = State(initialValue: old.map { Yuan.input($0.singleFen) } ?? "30")
        _monthly = State(initialValue: old.map { Yuan.input($0.monthlyFen) } ?? "300")
        _days = State(initialValue: old.map { max(1, min(365, Int(($0.expires - $0.granted + 86399) / 86400))) } ?? 90)
    }

    private var book: RuleBook { request.book }
    private var category: LedgerCategory? { book.categories.first { $0.id == categoryID } }
    private var draft: RuleDraft? {
        guard let source, let category, let per = Yuan.parse(single), let total = Yuan.parse(monthly)
        else { return nil }
        let value = RuleDraft(source: source, category: category, singleFen: per, monthlyFen: total, days: days)
        return value.valid ? value : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let suggestion = request.suggestion {
                    evidence(suggestion)
                } else if request.previous == nil {
                    shortcut
                }
                scope
                limits
                Section {
                    Button(action: preview) {
                        Label("预览规则", systemImage: "doc.text.magnifyingglass")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .disabled(draft == nil || preparing)
                    .accessibilityIdentifier("rule.preview")
                } footer: {
                    Text("预览不会修改账本。核对并确认后，规则才会生效。")
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .navigationTitle(request.suggestion != nil ? "规则草稿" : (request.previous == nil ? "新建规则" : "修改规则"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("rule.cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editing = nil }
                }
            }
            .navigationDestination(
                isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })
            ) {
                if let plan {
                    RuleConfirmation(plan: plan, saving: saving, approve: { approve(plan) })
                }
            }
        }
        .disabled(preparing || saving)
        .interactiveDismissDisabled(saving)
        .privacySensitive()
        .overlay { if phase != .active { FolioTheme.canvas.ignoresSafeArea() } }
        .alert("请重新核对规则", isPresented: $stale) {
            Button("返回规则列表") { dismiss() }
        } message: {
            Text("预览已失效或账本暂不可用。这次没有启用规则。")
        }
    }

    private func evidence(_ suggestion: RuleSuggestion) -> some View {
        Section {
            DisclosureGroup {
                ForEach(suggestion.examples) { item in
                    let style = Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier: "zh_CN"))
                    LabeledContent(
                        "\(item.day)  \(item.occurredAt.formatted(style))", value: Yuan.format(item.amountFen)
                    )
                    .font(.subheadline).monospacedDigit()
                    .accessibilityIdentifier("habits.example")
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label("为什么推荐", systemImage: "sparkles").font(.subheadline.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                    Text(suggestion.reason + "查看最近 3 笔。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("habits.evidence")
        } footer: {
            Text("原账单保持不变。可调整分类、额度和有效期，确认后才会应用到新支出。")
        }
        .listRowBackground(FolioTheme.card)
    }

    private var shortcut: some View {
        Section {
            DisclosureGroup {
                TextField("输入规则", text: $sentence, axis: .vertical)
                    .lineLimit(2...5).focused($editing, equals: .sentence)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("rule.sentence")
                Text("例如「工资卡 支付宝 云朵小铺 单笔30元 每月300元 归到餐饮」。名称需与账本一致。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("填入下方表单", action: applyPhrase).disabled(sentence.isEmpty)
                    .accessibilityIdentifier("rule.fill")
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } label: {
                Label("用一句话填写", systemImage: "text.bubble")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    @ViewBuilder
    private var selectedSource: some View {
        if let source {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.merchant).font(.headline)
                Text(source.details).font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            Label("选择商户和扣款账户", systemImage: "creditcard")
        }
    }

    private var scope: some View {
        Section {
            if request.previous == nil && request.suggestion == nil {
                NavigationLink {
                    RuleSourcePicker(sources: book.sources, selected: $source)
                } label: {
                    selectedSource
                }
                .accessibilityIdentifier("rule.source")
            } else {
                selectedSource
            }
            Picker("归入分类", selection: $categoryID) {
                Text("请选择").tag("")
                ForEach(book.categories, id: \.id) { category in
                    Text(category.path).tag(category.id)
                }
            }
            .accessibilityIdentifier("rule.category")
        } header: {
            Text("匹配范围")
        } footer: {
            Text("商户全名、账单来源、导入账号和扣款账户都要一致。")
        }
        .listRowBackground(FolioTheme.card)
    }

    private var limits: some View {
        Section {
            amount("单笔上限", $single, .single, id: "rule.single")
            amount("每月累计上限", $monthly, .monthly, id: "rule.monthly")
            Picker("有效期", selection: $days) {
                ForEach([7, 30, 90, 180, 365], id: \.self) { value in
                    Text("\(value) 天").tag(value)
                }
                if ![7, 30, 90, 180, 365].contains(days) {
                    Text("\(days) 天").tag(days)
                }
            }
            .accessibilityIdentifier("rule.duration")
        } header: {
            Text("授权额度")
        } footer: {
            if let per = Yuan.parse(single), let total = Yuan.parse(monthly), per > 0, total >= per {
                Text("按导入时的北京时间逐月累计。更改或停用规则、撤销分类都不会重置已用额度。")
            } else {
                Text("请输入大于 0 的金额，最多两位小数。每月上限不能低于单笔上限。")
                    .foregroundStyle(FolioTheme.danger)
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func amount(_ title: String, _ value: Binding<String>, _ field: Field, id: String) -> some View {
        HStack {
            Text(title).layoutPriority(1)
            Spacer(minLength: 4)
            Text("¥").foregroundStyle(.secondary)
            TextField(title, text: value)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .focused($editing, equals: field).monospacedDigit()
                .frame(maxWidth: 128).accessibilityIdentifier(id)
        }
    }

    private func applyPhrase() {
        editing = nil
        guard let phrase = RulePhrase.parse(sentence, sources: book.sources, categories: book.categories) else {
            message = "未找到唯一匹配，请核对名称和金额，或直接选择下方选项。"
            return
        }
        source = phrase.source
        categoryID = phrase.category.id
        single = Yuan.input(phrase.singleFen)
        monthly = phrase.monthlyFen.map(Yuan.input) ?? ""
        message = phrase.monthlyFen == nil ? "已填写，请补充每月累计上限。" : "已填写，请继续核对金额和有效期。"
    }

    private func preview() {
        guard let draft, phase == .active, !preparing else { return }
        editing = nil
        preparing = true
        Task {
            defer { preparing = false }
            do {
                let fresh = try await ledger.ruleBook()
                guard fresh.scope == book.scope, phase == .active else { throw AgentFailure.stale }
                if let suggestion = request.suggestion { try ledger.habits.validate(suggestion, in: ledger) }
                plan = try fresh.preview(draft, suggestion: request.suggestion)
            } catch { stale = true }
        }
    }

    private func approve(_ value: RulePreview) {
        guard !saving, value.id == plan?.id, phase == .active else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await ledger.enableRule(value)
                dismiss()
            } catch { stale = true }
        }
    }
}

private struct RuleSourcePicker: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [RuleSource]
    @Binding var selected: RuleSource?
    @State private var query = ""

    var body: some View {
        List {
            ForEach(
                sources.filter {
                    query.isEmpty || ($0.merchant + " " + $0.details).localizedCaseInsensitiveContains(query)
                }
            ) { item in
                Button {
                    selected = item
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.merchant).font(.headline).foregroundStyle(.primary)
                            Text(item.details).font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
                        }
                        Spacer(minLength: 4)
                        if selected?.id == item.id { Image(systemName: "checkmark") }
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .accessibilityIdentifier("rule.merchant")
            }
            .listRowBackground(FolioTheme.card)
        }
        .searchable(text: $query, prompt: "商户、来源或账户")
        .scrollContentBackground(.hidden)
        .folioCanvasBackground()
        .navigationTitle("选择商户")
        .navigationBarTitleDisplayMode(.inline)
    }
}
