import SwiftUI

enum ModelRequestMode: Equatable {
    case connection(UUID)
    case example(UUID)
    case personal
    case analysis

    var isConnection: Bool {
        if case .connection = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .connection: "测试连接"
        case .example: "虚构账单试用"
        case .personal: "AI 建议"
        case .analysis: "AI 提醒排序"
        }
    }

    var sendTitle: String {
        switch self {
        case .connection: "发送连接测试"
        case .example: "发送虚构摘要"
        case .personal, .analysis: "仅发送这一次"
        }
    }
}

struct ModelRequestView: View {
    let mode: ModelRequestMode
    var showAnalysis: ((FinancialSignal) -> Void)?
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var goal = ModelGoal.reconcile
    @State private var fields: ModelFields = .counts
    @State private var selection: Set<FinancialSignal>?
    @State private var disclosedTo: UUID?
    @State private var error: String?
    @State private var owner: UUID?
    @State private var focus: AgentFocus?
    @State private var needsPermission = false
    @State private var noItems = false
    @State private var refresh = 0

    private var session: ModelSession { ledger.models }
    private var expired: Bool { owner.map { !session.owns($0, in: ledger) } ?? false }
    private var waitingForReply: Bool { owner != nil && !expired && session.busy }

    var body: some View {
        // Stay on the presenting tab's stack, even when private content expires.
        ZStack {
            if phase != .active {
                Color.clear
            } else if expired {
                ContentUnavailableView {
                    Label("预览已失效", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("服务、账本或当前预览已变化，请重新核对发送内容。")
                } actions: {
                    Button("重新预览") { refresh += 1 }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("models.refresh")
                }
            } else if waitingForReply {
                waiting
            } else if let owner, let result = session.result {
                ModelResultView(result: result, mode: mode, owner: owner) { choice in
                    if mode == .analysis, phase == .active, let showAnalysis,
                        let signal = session.financialSignal(for: choice, owner: owner, in: ledger)
                    {
                        showAnalysis(signal)
                        session.discard(owner)
                        dismiss()
                        return
                    }
                    guard phase == .active, mode == .personal,
                        let target = session.focus(for: choice, owner: owner, in: ledger),
                        (try? ledger.validateFocus(target)) != nil
                    else {
                        session.discard(owner)
                        return
                    }
                    focus = target
                }
            } else if let error {
                ContentUnavailableView {
                    Label("暂时无法完成", systemImage: "exclamationmark.circle")
                } description: {
                    Text(error).accessibilityIdentifier("models.request.error")
                } actions: {
                    Button("重新预览") { refresh += 1 }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("models.refresh")
                }
            } else if needsPermission {
                configure
            } else if noItems {
                ContentUnavailableView(
                    "暂时没有可分析的项目", systemImage: "checkmark.circle",
                    description: Text(mode == .analysis ? "可排序的提醒不足两项。本次没有发送请求。" : "没有待核对记录或近期小额消费。本次没有发送请求。"))
            } else if let owner, let preview = session.preview, preview.id == owner, let settings = session.settings {
                disclosure(preview, settings)
            } else if mode == .analysis, selection?.isEmpty == true, let report = ledger.currentAnalysis {
                List {
                    Section {
                        Text("尚未选中提醒。请重新勾选本次要分享的类型，再核对发送内容。")
                            .accessibilityIdentifier("models.noSelection")
                    }
                    .listRowBackground(FolioTheme.card)
                    signalToggles(report)
                }
                .scrollContentBackground(.hidden)
            } else {
                ProgressView("正在准备本机预览")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .folioCanvasBackground()
        .navigationTitle(mode.title)
        .navigationBarBackButtonHidden(true)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(waitingForReply ? "取消" : "关闭") {
                    session.discard(owner)
                    dismiss()
                }
                .accessibilityIdentifier("models.close")
            }
        }
        .sheet(
            item: $focus,
            onDismiss: {
                if expired { dismiss() }
            }
        ) { selection in
            AgentFocusSheet(focus: selection)
        }
        .task(id: refresh) { await prepare() }
        .onDisappear { session.discard(owner) }
        .onChange(of: phase) { if phase != .active { session.discard(owner) } }
        .overlay { if phase != .active { Color(.systemBackground).ignoresSafeArea() } }
        .privacySensitive()
        .accessibilityHidden(phase != .active)
    }

    private var waiting: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("正在等待模型响应").font(.headline)
            Text("取消后不会重试，已发送的请求可能计费。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("models.waiting")
    }

    private var configure: some View {
        ContentUnavailableView {
            Label("仅在本机整理", systemImage: "lock.shield")
        } description: {
            if mode == .analysis {
                Text("要请模型排序，请在「AI 与隐私」中选择服务，打开「允许用于本账本」及「允许分享财务提醒类型」。每次发送都需要你确认。")
            } else {
                Text("在「AI 与隐私」添加服务，打开「允许用于本账本」后，可逐次预览分享内容。")
            }
        } actions: {
            NavigationLink {
                ModelSettingsView()
            } label: {
                Text("AI 与隐私")
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("models.configure")
        }
    }

    private func disclosure(_ preview: ModelPreview, _ settings: ModelPreferences) -> some View {
        let limit = settings.month.limit
        let used = settings.month.attempts
        return List {
            Section {
                ModelDestinationLabel(profile: preview.profile)
            } header: {
                Text("仅发往此服务")
            } footer: {
                Text("确认后会联网请求上方服务，测试和试用也可能计费。服务商可能保留你发送的内容。")
            }
            .listRowBackground(FolioTheme.card)
            if mode == .personal, let grant = settings.permission {
                Section {
                    Picker(
                        "侧重点",
                        selection: Binding(
                            get: { goal },
                            set: {
                                goal = $0
                                rebuild()
                            })
                    ) {
                        Text("核对流水").tag(ModelGoal.reconcile)
                        Text("关注消费").tag(ModelGoal.spending)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("models.goal")
                    ModelFieldToggles(allowed: grant.fields, selected: fields) { next in
                        fields = next
                        rebuild()
                    }
                } header: {
                    Text("仅限本次")
                } footer: {
                    Text("不会发送账户、原始账单、交易时间、商户名、备注或精确金额。")
                }
                .listRowBackground(FolioTheme.card)
            }
            if mode == .analysis, let report = ledger.currentAnalysis {
                signalToggles(report)
            } else {
                ModelDisclosureRows(prompt: preview.prompt, mode: mode)
            }
            Section {
                DisclosureGroup("查看发送原文") {
                    Text(verbatim: preview.prompt.query.instruction)
                    Text(verbatim: preview.prompt.query.payload)
                        .accessibilityIdentifier("models.payload")
                }
                .font(.footnote.monospaced())
            } footer: {
                Text("以上是模型提示和本次输入。请求还包含模型名称、协议参数与认证信息。密钥不会加入提示。")
            }
            .listRowBackground(FolioTheme.card)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Text(used < limit ? "本月已占用 \(used) / \(limit) 次 · 本次可能计费" : "本月请求次数已用完")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    send(preview.id)
                } label: {
                    Text(mode.sendTitle).font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .accessibilityIdentifier("models.send")
                .disabled(used >= limit || (mode == .analysis && !preview.prompt.canRankSignals))
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .frame(maxWidth: .infinity).background(.regularMaterial)
        }
    }

    private func signalToggles(_ report: FinancialAnalysis) -> some View {
        Section {
            ForEach(report.rankingSignals, id: \.self) { signal in
                let selected = selection?.contains(signal) == true
                Toggle(
                    signal.title,
                    isOn: Binding(
                        get: { selected },
                        set: { enabled in
                            if enabled { selection?.insert(signal) } else { selection?.remove(signal) }
                            rebuild()
                        })
                )
                .accessibilityIdentifier("models.signal.\(signal.rawValue)")
            }
        } header: {
            Text("本次分享的提醒类型")
        } footer: {
            Text("至少选两项才能排序。服务商可以据此推知你的财务状况。只发送勾选的类型和随机编号，金额、笔数、日期、账户和心愿名称都留在本机。")
            if !report.outlookSignals.isEmpty {
                Text("未来 90 天的提醒默认不勾选。预计收入、还款比例和规划建议保留在本机。")
            }
            if !report.budgetSignals.isEmpty {
                Text("预算提醒默认不勾选。额度、项目、分类和调整理由保留在本机，模型只能排列提醒顺序。")
            }
            if report.signals.contains(.wishGap) {
                Text("心愿提醒按优先心愿的目标价和现金合计计算，临时试算不会更改本次提醒。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func prepare() async {
        guard phase == .active else { return }
        error = nil
        owner = nil
        needsPermission = false
        noItems = false
        do {
            try await session.reload()
            guard phase == .active, !Task.isCancelled else { return }
            if mode == .analysis {
                guard let report = ledger.currentAnalysis, report.rankingSignals.count >= 2 else {
                    noItems = true
                    return
                }
                guard let binding = ledger.modelBinding, let settings = session.settings,
                    settings.active(in: binding) != nil, settings.permission?.allowsFinancialTopics == true
                else {
                    needsPermission = true
                    return
                }
                selection = report.previewSelection(retaining: selection)
            } else if mode == .personal {
                guard let binding = ledger.modelBinding, let settings = session.settings,
                    settings.active(in: binding) != nil, let grant = settings.permission
                else {
                    needsPermission = true
                    return
                }
                // Retrying or returning from the background must never turn
                // a field back on after the user removed it for this request.
                if let disclosedTo {
                    fields = disclosedTo == grant.profileID ? fields.intersection(grant.fields) : .counts
                } else {
                    fields = grant.fields
                }
                disclosedTo = grant.profileID
            }
            rebuild()
        } catch {
            if !Task.isCancelled { self.error = RemoteModelError.message(for: error) }
        }
    }

    private func rebuild() {
        guard !expired, phase == .active else { return }
        do {
            switch mode {
            case .connection(let id): try session.prepareCheck(id, example: false)
            case .example(let id): try session.prepareCheck(id, example: true)
            case .analysis:
                guard let selection, !selection.isEmpty else {
                    session.discard(owner)
                    owner = nil
                    return
                }
                try session.prepareAnalysis(in: ledger, signals: selection)
            case .personal:
                if case .ready(_, let report) = ledger.agent.state, report.findings.isEmpty,
                    report.small.entries.isEmpty
                {
                    noItems = true
                    return
                }
                try session.prepareReview(in: ledger, goal: goal, fields: fields)
            }
            owner = session.preview?.id
        } catch {
            owner = nil
            self.error = RemoteModelError.message(for: error)
        }
    }

    private func send(_ id: UUID) {
        guard phase == .active, owner == id, session.owns(id, in: ledger), !session.busy else { return }
        Task {
            do { try await session.send(id, in: ledger) } catch {
                if phase == .active { self.error = RemoteModelError.message(for: error) }
            }
        }
    }
}
