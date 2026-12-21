import SwiftUI

/// Keep the exact book the user reviewed until the grant is accepted or rejected.
struct PostingEditRequest: Identifiable {
    let id = UUID()
    let book: PostingBook
    let previous: StandingRule?
    var defaultInput: PostingInput = .both
}

struct PostingRuleEditor: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let request: PostingEditRequest
    @State private var provider: StatementSource
    @State private var accountID: String
    @State private var merchant: String?
    @State private var input: PostingInput
    @State private var includeNotices: Bool
    @State private var single: String
    @State private var daily: String
    @State private var monthly: String
    @State private var days: Int?
    @State private var confirming = false
    @State private var saving = false
    @State private var stale = false
    @FocusState private var editing: Limit?

    private enum Limit: String { case single, daily, monthly }

    init(request: PostingEditRequest) {
        self.request = request
        let old = request.previous?.draft
        let accounts = request.book.accounts
        _provider = State(initialValue: old?.provider ?? .alipay)
        _accountID = State(initialValue: old?.accountID ?? (accounts.count == 1 ? accounts[0].id : ""))
        _merchant = State(initialValue: old?.merchant)
        _input = State(initialValue: old?.input ?? request.defaultInput)
        _includeNotices = State(initialValue: old?.includeNotices == true)
        _single = State(initialValue: old.map { Yuan.input($0.singleFen) } ?? "50")
        _daily = State(initialValue: old.map { Yuan.input($0.dailyFen) } ?? "150")
        _monthly = State(initialValue: old.map { Yuan.input($0.monthlyFen) } ?? "1500")
        _days = State(initialValue: old?.days)
    }

    private var account: ImportAccount? { request.book.accounts.first { $0.id == accountID } }
    private var usesNotices: Bool { input == .notices || includeNotices }
    private var canUseNotices: Bool {
        guard let account else { return provider != .bank }
        return PostingDraft.supportsNotices(provider: provider, account: account.kind)
    }
    private var merchants: [String] { request.book.merchants(provider: provider, accountID: accountID) }
    private var draft: PostingDraft? {
        guard let per = Yuan.parse(single), let day = Yuan.parse(daily), let month = Yuan.parse(monthly) else {
            return nil
        }
        return PostingDraft(
            provider: provider, accountID: accountID, merchant: merchant, input: input,
            singleFen: per, dailyFen: day, monthlyFen: month, days: days,
            includeNotices: input != .notices && includeNotices ? true : nil)
    }

    private var issue: String? {
        guard account != nil else { return "请选择实际扣款账户。" }
        if usesNotices && !canUseNotices {
            return "支付通知仅支持支付宝、微信支付或云闪付绑定的储蓄卡和信用卡。"
        }
        if let merchant, !merchants.contains(merchant) {
            return request.previous == nil ? "请为所选来源和账户重新选择商户范围。" : "此商户缺少有效的确认记录，暂时无法授权。"
        }
        guard let draft, draft.valid else {
            return "请填写正数，最多两位小数。每日上限不能低于单笔上限，每月上限不能低于每日上限。"
        }
        if request.previous == nil && request.book.rules.contains(where: { $0.draft.id == draft.id }) {
            return "这个范围已有规则，请返回列表修改或重新授权。"
        }
        if request.book.conflicts(with: draft) {
            return "同一来源和账户下，已确认商户规则与指定商户规则不能同时启用。请先停用冲突的规则。"
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                scope
                limits
                Section {
                    Button {
                        editing = nil
                        confirming = true
                    } label: {
                        Text("核对授权").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .disabled(issue != nil)
                    .accessibilityIdentifier("posting.review")
                } footer: {
                    if let issue {
                        Text(issue).foregroundStyle(FolioTheme.danger).accessibilityIdentifier("posting.issue")
                    } else {
                        Text("仅在本机识别。恢复备份后需要重新授权。")
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .navigationTitle(request.previous == nil ? "新建规则" : "修改授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("posting.cancel")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { editing = nil }
                }
            }
            .alert("允许自动入账？", isPresented: $confirming, presenting: draft) { value in
                Button(request.previous == nil ? "确认启用" : "确认更新并启用") { enable(value) }
                    .accessibilityIdentifier("posting.confirm")
                Button("返回修改", role: .cancel) {}
            } message: { value in
                Text(summary(value))
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .privacySensitive()
        .overlay { if phase != .active { FolioTheme.canvas.ignoresSafeArea() } }
        .alert("请重新核对授权", isPresented: $stale) {
            Button("刷新规则列表") { dismiss() }
        } message: {
            Text("账本可能已更新或暂时不可用。请刷新后核对规则状态。")
        }
    }

    private var scope: some View {
        Section {
            if let previous = request.previous {
                LabeledContent("账单来源", value: provider.name)
                LabeledContent("扣款账户", value: account?.name ?? previous.accountName)
                LabeledContent("商户", value: merchant ?? "已确认过的商户")
            } else {
                Picker("账单来源", selection: $provider) {
                    ForEach(StatementSource.allCases, id: \.self) { source in
                        Text(source.name).tag(source).disabled(usesNotices && source == .bank)
                    }
                }
                .accessibilityIdentifier("posting.provider")
                Picker("扣款账户", selection: $accountID) {
                    Text("请选择").tag("")
                    ForEach(request.book.accounts) { item in
                        Text(item.name).tag(item.id)
                            .disabled(
                                usesNotices && !PostingDraft.supportsNotices(provider: provider, account: item.kind))
                    }
                }
                .accessibilityIdentifier("posting.account")
                Picker("商户", selection: $merchant) {
                    if let merchant, !merchants.contains(merchant) {
                        Text("请重新选择").tag(Optional(merchant)).disabled(true)
                    }
                    Text("已确认过的商户").tag(nil as String?)
                    ForEach(merchants, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .disabled(account == nil)
                .accessibilityIdentifier("posting.merchant")
            }
            Picker("入账凭证", selection: $input) {
                ForEach(PostingInput.allCases, id: \.self) { type in
                    Text(type.rawValue).tag(type).disabled(type == .notices && !canUseNotices)
                }
            }
            .accessibilityIdentifier("posting.input")
            .onChange(of: input) { if input == .notices { includeNotices = false } }
            if input != .notices {
                Toggle("同时允许支付通知", isOn: $includeNotices)
                    .disabled(!canUseNotices && !includeNotices)
                    .accessibilityIdentifier("posting.includeNotices")
            }
        } header: {
            Text("匹配范围")
        } footer: {
            Text(
                merchant == nil
                    ? "仅匹配未设置别名的默认平台账号。新商户需先手动确认，之后的支出才可自动入账。"
                    : "仅匹配未设置别名的默认平台账号，且商户全名必须一致。")
            if usesNotices {
                Text("请分别允许接收支付平台和银行通知。打开 folio 后，两方的新通知核对一致才会入账。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private var limits: some View {
        Section {
            amount("单笔上限", $single, .single)
            amount("每日上限", $daily, .daily)
            amount("每月上限", $monthly, .monthly)
            Picker("有效期", selection: $days) {
                Text("长期，直至停用").tag(nil as Int?)
                ForEach([30, 90, 365], id: \.self) { Text("\($0) 天").tag(Optional($0)) }
            }
            .accessibilityIdentifier("posting.duration")
        } header: {
            Text("授权额度")
        } footer: {
            Text("有效期从本次确认起算。按北京时间累计，撤销、停用或修改均不重置已用额度。")
        }
        .listRowBackground(FolioTheme.card)
    }

    private func amount(_ label: String, _ value: Binding<String>, _ field: Limit) -> some View {
        HStack {
            Text(label).layoutPriority(1)
            Spacer(minLength: 4)
            Text("¥").foregroundStyle(.secondary)
            TextField(label, text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .focused($editing, equals: field).monospacedDigit().frame(maxWidth: 128)
                .accessibilityIdentifier("posting.\(field.rawValue)")
        }
    }

    private func summary(_ value: PostingDraft) -> String {
        let term = value.days.map { "确认起 \($0) 天内" } ?? "长期有效，直至停用"
        let detail =
            value.acceptsNotices
            ? "请分别允许接收\(value.provider.name)和银行通知。通知可能伪造，仅在打开 folio 后核对两方新通知，一致才会入账。"
            : "分享和另行授权的快捷指令、邮箱附件共用适用的规则与限额。"
        return """
            \(value.provider.name)默认账号 · \(account?.name ?? "") · \(value.inputLabel)
            \(value.merchant.map { "仅限「\($0)」" } ?? "已确认过的商户")

            单笔 \(Yuan.format(value.singleFen))，每日 \(Yuan.format(value.dailyFen))
            每月 \(Yuan.format(value.monthlyFen))，\(term)

            只处理启用后的支出。\(detail)新商户、超额和异常交易仍需确认。
            """
    }

    private func enable(_ value: PostingDraft) {
        guard phase == .active, !saving, value == draft, issue == nil else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await ledger.enablePosting(value, in: request.book)
                dismiss()
            } catch { stale = true }
        }
    }
}
