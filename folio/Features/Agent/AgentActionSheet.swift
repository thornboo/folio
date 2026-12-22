import SwiftUI

enum AgentActionRoute: Hashable {
    case classify
    case undo(String)
    case confirm(UUID)
}

struct AgentActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let personal: LedgerSession?
    let preferences: UserDefaults
    var importClassifications: Set<String>? = nil
    var ruleID: String? = nil
    var classificationTitle: String = "本批分类"
    var focus: AgentFocus?
    @State private var completedScope: Set<String>?
    @State private var openedSingle = false
    @State private var practice: LedgerSession?
    @State private var decisions = AgentDecisionSession()
    @State private var history = false
    @State private var path: [AgentActionRoute] = []
    @State private var message: String?
    @State private var problem: String?
    @State private var preparing = false
    @State private var request = 0

    private var ledger: LedgerSession? { personal ?? practice }
    private var demo: Bool { personal == nil }
    private var scope: Set<String>? {
        if let completedScope { return completedScope }
        guard let ruleID else { return importClassifications }
        return Set((decisions.book?.history ?? []).compactMap { $0.rule?.ruleID == ruleID ? $0.id : nil })
    }

    private var title: String {
        if completedScope != nil { return "本次操作" }
        if let focus { return focus.expenseIDs == nil ? "核对流水" : "小额消费" }
        if ruleID != nil { return "规则操作记录" }
        if importClassifications != nil { return classificationTitle }
        return demo ? "练习账本" : "账单操作"
    }
    private var revision: UUID? {
        if let ledger, case .ready(let data) = ledger.state { return data.revision }
        return nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                if phase != .active {
                    Color.clear
                } else if let book = decisions.book {
                    content(book)
                } else if problem == nil {
                    ProgressView("正在核对账本")
                } else {
                    ContentUnavailableView("暂时无法整理", systemImage: "exclamationmark.circle")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .folioCanvasBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("actions.close")
                }
            }
            .navigationDestination(for: AgentActionRoute.self) { route in
                if let book = decisions.book {
                    switch route {
                    case .classify:
                        AgentCategorySelection(book: book, entryIDs: focus?.expenseIDs, present: propose)
                    case .undo(let group):
                        AgentUndoSelection(book: book, group: group, scope: scope, present: undo)
                    case .confirm(let id):
                        if let plan = decisions.preview, plan.id == id {
                            AgentConfirmation(
                                plan: plan, demo: demo, busy: decisions.busy,
                                manualReview: focus == nil || plan.isUndo ? nil : book.snapshot,
                                cancel: {
                                    decisions.cancelPreview()
                                    if !plan.isUndo, focus?.single != nil {
                                        dismiss()
                                        return
                                    }
                                    if path.last == route { path.removeLast() }
                                }, confirm: { commit(plan) })
                        }
                    }
                }
            }
        }
        .disabled(preparing || decisions.busy)
        .interactiveDismissDisabled(decisions.busy)
        .overlay { if phase != .active { Color(.systemBackground).ignoresSafeArea() } }
        .accessibilityHidden(phase != .active)
        .privacySensitive()
        .onChange(of: decisions.preview?.id) {
            if let id = decisions.preview?.id { path.append(.confirm(id)) }
        }
        .alert("请重新核对", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            if focus == nil || completedScope != nil {
                Button("刷新") { request += 1 }
            }
            Button("关闭", role: .cancel) { dismiss() }
        } message: {
            Text(problem ?? "")
        }
        .task(id: request) { await load() }
        .onChange(of: phase) {
            if focus != nil, phase != .active {
                clear()
                dismiss()
                return
            }
            if phase == .active { request += 1 } else { clear() }
        }
        .onChange(of: revision) {
            guard phase == .active, !decisions.busy, let book = decisions.book,
                book.snapshot.revision != revision
            else { return }
            clear()
            if focus != nil {
                dismiss()
                return
            }
            request += 1
        }
        .onDisappear {
            decisions.clear()
            practice?.lock()
        }
    }

    private func content(_ book: AgentActionBook) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if scope == nil && focus == nil {
                    Picker("当前页面", selection: $history) {
                        Text("整理建议").tag(false)
                        Text("操作记录").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("actions.section")
                }
                if let message {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.positive)
                        .accessibilityIdentifier("actions.result")
                }
                if let focus, completedScope == nil {
                    AgentFocusPanel(focus: focus, book: book, propose: propose)
                } else {
                    totals(book)
                    if history || scope != nil {
                        AgentDecisionHistory(book: book, scope: scope, reverse: undo)
                    } else {
                        AgentSuggestions(book: book, propose: propose)
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: history) { message = nil }
    }

    private func totals(_ book: AgentActionBook) -> some View {
        let data = book.snapshot
        return LedgerBanner {
            HStack {
                Label(demo ? "虚构数据" : "我的账本", systemImage: demo ? "square.stack.3d.up" : "book.closed")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                Spacer()
                Text("\(data.imports.pending.count) 笔待核对").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("actions.pending")
            }
            Text(data.cashFen.map(Yuan.format) ?? "暂不可用")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                .accessibilityIdentifier("actions.cash")
            Text("现金余额 · \(demo ? "当日" : "今日")净支出 \(Yuan.format(data.todayExpenseFen))")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("actions.spending")
        }
    }

    private func clear() {
        decisions.clear()
        path.removeAll()
        problem = nil
        message = nil
    }

    private func load() async {
        guard phase == .active, !decisions.busy else { return }
        do {
            #if DEBUG
                if demo && practice == nil {
                    let data = try await AgentDemo.practice()
                    try Task.checkCancellation()
                    guard phase == .active else { return }
                    practice = LedgerSession(practice: data, preferences: preferences)
                }
            #endif
            guard let ledger else { return }
            if let focus, completedScope == nil { try ledger.validateFocus(focus) }
            if demo { await ledger.load() }
            try Task.checkCancellation()
            guard phase == .active else { return }
            let before = revision
            do {
                try await decisions.load(from: ledger)
            } catch AgentFailure.stale where before != revision {
                // A foreground refresh may have replaced the read-only snapshot.
                try Task.checkCancellation()
                guard phase == .active else { return }
                try await decisions.load(from: ledger)
            }
            if let focus, completedScope == nil {
                try ledger.validateFocus(focus)
                if !openedSingle, let change = focus.single?.proposal {
                    openedSingle = true
                    try await decisions.prepare([change], in: ledger, focus: focus)
                }
            } else if let count = decisions.book?.recovered, count > 0 {
                message = "已核实上次提交，可在操作记录中查看。"
            }
        } catch {
            guard !Task.isCancelled, phase == .active else { return }
            if error as? AgentFailure == .stale {
                failed(error)
                return
            }
            problem = "未能读取当前账本或操作记录。请刷新后再试。"
        }
    }

    private func propose(_ changes: [AgentChange]) {
        guard let ledger, phase == .active, !preparing, !decisions.busy else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { try await decisions.prepare(changes, in: ledger, focus: focus) } catch { failed(error) }
        }
    }

    private func undo(_ ids: [String]) {
        guard let ledger, phase == .active else { return }
        do { try decisions.prepareUndo(ids, in: ledger) } catch { failed(error) }
    }

    private func commit(_ plan: AgentPlan) {
        guard let ledger, !decisions.busy, phase == .active else { return }
        Task {
            do {
                try await decisions.confirm(plan.id, in: ledger)
                guard phase == .active else { return }
                if focus != nil && !plan.isUndo { completedScope = Set(plan.steps.requests.map(\.uuidString)) }
                path.removeAll()
                try await decisions.load(from: ledger)
                message = plan.completion
            } catch { failed(error) }
        }
    }

    private func failed(_ error: Error) {
        guard phase == .active else { return }
        clear()
        if error as? AgentFailure == .verifying || error is CancellationError {
            problem = "正在核对结果。请查看操作记录，避免重复提交。"
        } else if error as? AgentFailure == .stale {
            problem = "账单、分类或确认状态已经变化。请返回后重新选择。"
        } else {
            problem = "未能完成操作。请刷新并查看操作记录。"
        }
    }
}
