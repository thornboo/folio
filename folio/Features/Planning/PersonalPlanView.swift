import SwiftUI

struct FundingPresentation: Identifiable {
    let id = UUID()
    let key: FinancialAnalysis.Key
    let intent: FundingIntent
}

enum FundingEditor {
    case settings
    case newGoal(Int64)
    case savings(SavingsGoal, FundingOffer)
    case wish(Wish, FundingOffer)

    @MainActor @ViewBuilder func form(in snapshot: LedgerSnapshot) -> some View {
        switch self {
        case .settings: PlanningEditor(plan: snapshot.plan)
        case .newGoal(let amount): SavingsGoalEditor(suggestedTarget: amount)
        case .savings(let goal, let offer):
            SavingsMoneyEditor(goal: goal, snapshot: snapshot, mode: .reserve, funding: offer)
        case .wish(let wish, let offer):
            WishMoneyEditor(wish: wish, snapshot: snapshot, releasing: false, funding: offer)
        }
    }
}

struct PersonalPlanView: View {
    let item: FundingPresentation
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("maskAmounts") private var hidden = false
    @AppStorage("smallExpenseLimitFen") private var smallLimit = SmallSpending.defaultLimit
    @State private var basis: FundingBasis?
    @State private var failed = false
    @State private var editor: (target: FundingEditor, snapshot: LedgerSnapshot)?
    @State private var showingEditor = false

    // A save replaces the snapshot while an editor can still own keyboard focus.
    // Keep its presenter alive until SwiftUI finishes dismissing that editor.
    private func retireIfStale() {
        guard !ledger.saving, ledger.analysisKey != item.key else { return }
        if editor != nil {
            showingEditor = false
        } else {
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !hidden, case .ready(let snapshot) = ledger.state, snapshot.revision == item.key.revision {
                    if let basis {
                        FundingCalculator(initial: item.intent, basis: basis) { target in
                            guard editor == nil, ledger.analysisKey == item.key, phase == .active else { return }
                            editor = (target, snapshot)
                            showingEditor = true
                        }
                    } else if failed {
                        ContentUnavailableView(
                            "暂时无法试算", systemImage: "calendar.badge.exclamationmark",
                            description: Text("请先核对资金计划中的账户、生活费和到期款项。"))
                    } else {
                        ProgressView("正在核对账本")
                    }
                } else {
                    Color.clear
                }
            }
            .folioCanvasBackground()
            .navigationTitle("个性化方案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("funding.close")
                }
            }
        }
        .task {
            guard item.key == ledger.analysisKey, case .ready(let snapshot) = ledger.state else {
                dismiss()
                return
            }
            do {
                let result = try await AgentCoordinator.funding(in: snapshot, limitFen: item.key.limitFen)
                try Task.checkCancellation()
                guard item.key == ledger.analysisKey else {
                    dismiss()
                    return
                }
                basis = result
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
        .sheet(
            isPresented: $showingEditor,
            onDismiss: {
                editor = nil
                retireIfStale()
            }
        ) {
            if let editor {
                let visible = phase == .active && !hidden && (ledger.saving || ledger.analysisKey == item.key)
                AmountVisibilityGate { editor.target.form(in: editor.snapshot) }
                    .privacySensitive()
                    .opacity(visible ? 1 : 0)
                    .accessibilityHidden(!visible)
                    .allowsHitTesting(visible)
            }
        }
        .onChange(of: ledger.analysisKey) { retireIfStale() }
        .onChange(of: hidden) { if hidden { dismiss() } }
        .onChange(of: smallLimit) { dismiss() }
        .onChange(of: phase) { if phase == .background { dismiss() } }
        .privacySensitive()
        .opacity(phase == .active && !hidden ? 1 : 0)
        .accessibilityHidden(phase != .active || hidden)
    }
}

private struct FundingCalculator: View {
    enum Mode: String, CaseIterable {
        case balanced = "按习惯"
        case save = "想多存"
        case daily = "每天花"
        case maximum = "存款上限"
    }

    let basis: FundingBasis
    let edit: (FundingEditor) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode: Mode
    @State private var savings = ""
    @State private var spending = ""
    @FocusState private var editing: Bool

    init(initial: FundingIntent, basis: FundingBasis, edit: @escaping (FundingEditor) -> Void) {
        self.basis = basis
        self.edit = edit
        switch initial {
        case .balanced: _mode = State(initialValue: .balanced)
        case .maximum: _mode = State(initialValue: .maximum)
        case .save(let amount):
            _mode = State(initialValue: .save)
            _savings = State(initialValue: Yuan.input(amount))
        case .daily(let amount):
            _mode = State(initialValue: .daily)
            _spending = State(initialValue: Yuan.input(amount))
        }
    }

    private var trial: FundingPlan? {
        let intent: FundingIntent
        switch mode {
        case .balanced: intent = .balanced
        case .maximum: intent = .maximum
        case .save, .daily:
            guard let amount = Yuan.parse(mode == .save ? savings : spending), amount > 0 else { return nil }
            intent = mode == .save ? .save(amount) : .daily(amount)
        }
        return try? FundingPlan(intent, basis: basis)
    }

    var body: some View {
        let plan = trial
        let window = basis.forecast.window
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if typeSize.isAccessibilitySize {
                    modes.pickerStyle(.menu)
                } else {
                    modes.pickerStyle(.segmented)
                }
                FolioCard(padding: 19) {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(
                            window.usesPayday ? "距 \(window.endExclusive) 发薪还有 \(window.days) 天" : "从今天起 30 天 · 不预支收入",
                            systemImage: "calendar"
                        )
                        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                        if mode == .save || mode == .daily {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode == .save ? "本期想再存" : "每天打算花")
                                    .font(.subheadline.weight(.semibold))
                                AmountInput(text: mode == .save ? $savings : $spending, id: "funding.input")
                                    .focused($editing)
                            }
                            FolioDivider(inset: 0)
                        }
                        if let plan {
                            FundingHeadline(plan: plan, prefix: "funding")
                            if plan.canAllocate {
                                FundingSplit(plan: plan, total: basis.forecast.discretionaryFen)
                            }
                        } else {
                            Text(inputNote).font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("funding.note")
                        }
                    }
                }
                if let plan {
                    if plan.needsLivingCost {
                        Button {
                            editing = false
                            edit(.settings)
                        } label: {
                            Label("设置基本生活费", systemImage: "slider.horizontal.3")
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("funding.setFloor")
                    }
                    if plan.canAllocate && (plan.savingsFen > 0 || plan.wishesFen > 0) {
                        FundingChoices(plan: plan, basis: basis) { target in
                            editing = false
                            edit(target)
                        }
                    }
                    FundingDetails(plan: plan, basis: basis)
                }
                Label("在本机试算。只有在预留页面确认后，才会更新账本。", systemImage: "lock.shield")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 30)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if editing {
                    Spacer()
                    Button("完成") { editing = false }
                }
            }
        }
    }

    private var modes: some View {
        Picker("试算方式", selection: $mode) {
            ForEach(Mode.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
        }
        .accessibilityIdentifier("funding.mode")
        .onChange(of: mode) { editing = false }
    }

    private var inputNote: String {
        guard mode == .save || mode == .daily else { return "金额超出可计算范围，请核对账本。" }
        if !(mode == .save ? savings : spending).isEmpty { return "请填写大于零且在可计算范围内的金额。" }
        return mode == .save ? "输入金额，算算接下来每天还能花多少。" : "输入每日开销，算算本期还能存多少。"
    }
}
