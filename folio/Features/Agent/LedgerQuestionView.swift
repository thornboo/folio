import SwiftUI

struct LedgerQuestionView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @FocusState private var composing: Bool
    @State private var conversation = QuestionSession()
    @State private var draft = ""
    @State private var read: Task<Void, Never>?
    @State private var evidence: QuestionAnswer.Evidence?
    @State private var preview: QuestionPreview?
    @State private var funding: FundingPresentation?
    @State private var explanation: String?

    private var key: FinancialAnalysis.Key? {
        guard !hidden, phase == .active, let key = ledger.analysisKey, key.revision == snapshot.revision else {
            return nil
        }
        return key
    }

    private var canPreview: Bool {
        guard let binding = ledger.modelBinding, let settings = ledger.models.settings else { return false }
        return settings.permission?.allowsQuestionTopics == true && settings.active(in: binding) != nil
    }

    var body: some View {
        Group {
            if let key {
                transcript
                    .safeAreaInset(edge: .bottom, spacing: 0) { composer(key) }
            } else {
                Color.clear
            }
        }
        .folioCanvasBackground()
        .navigationTitle("问 folio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if key != nil {
                Button {
                    clear()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("清空并开始新对话")
                .accessibilityIdentifier("questions.reset")
                .disabled(conversation.history(in: ledger).isEmpty && draft.isEmpty && !conversation.busy)
                CreditVisibilityButton(hidden: $hidden)
            }
        }
        .task(id: key) {
            guard key != nil else { return }
            try? await ledger.models.reload()
        }
        .onChange(of: key) {
            if !ledger.saving || hidden || phase != .active { clear() }
        }
        .onDisappear { if evidence == nil && preview == nil && funding == nil { clear() } }
        .sheet(item: $funding) { item in
            PersonalPlanView(item: item)
        }
        .sheet(item: $evidence) { selected in
            NavigationStack {
                QuestionEvidenceView(evidence: selected, snapshot: snapshot, hidden: $hidden)
            }
        }
        .sheet(item: $preview) { item in
            NavigationStack {
                QuestionPreviewView(item: item) { owner in
                    guard item.key == key, preview?.id == item.id, item.text == input else { return false }
                    let before = conversation.history(in: ledger).last?.id
                    await conversation.ask(item.text, in: ledger, owner: owner)
                    guard let after = conversation.history(in: ledger).last?.id, before != after else { return false }
                    draft = ""
                    return true
                }
            }
        }
        .privacySensitive()
        .accessibilityHidden(key == nil)
    }

    private var transcript: some View {
        let history = conversation.history(in: ledger)
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if history.isEmpty {
                        QuestionSuggestions(payday: snapshot.plan.window.usesPayday, ask: ask)
                            .disabled(conversation.busy)
                    }
                    ForEach(history) { exchange in
                        QuestionBubble(
                            exchange: exchange, latest: history.last?.id == exchange.id,
                            openPlan: { intent in
                                guard let key else { return }
                                composing = false
                                funding = FundingPresentation(key: key, intent: intent)
                            }
                        ) { item in
                            composing = false
                            evidence = item
                        }
                        .id(exchange.id)
                    }
                    if conversation.busy {
                        ProgressView("正在核对本机账本").font(.footnote)
                    }
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: history.last?.id) { _, latest in
                guard let latest else { return }
                reader.scrollTo(latest, anchor: .top)
            }
        }
    }

    private var input: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func composer(_ key: FinancialAnalysis.Key) -> some View {
        let active = !input.isEmpty && !conversation.busy
        let history = conversation.history(in: ledger)
        return VStack(spacing: 8) {
            if !history.isEmpty && input.isEmpty && !composing {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(conversation.followUps(in: ledger), id: \.self) { prompt in
                            Button(prompt) { ask(prompt) }
                                .font(.footnote.weight(.medium))
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                .accessibilityIdentifier("questions.follow.\(prompt)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .disabled(conversation.busy)
            }
            if let explanation {
                Text(explanation).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if canPreview && active && !QuestionSketch.localOnly(input) {
                    Button {
                        guard let sketch = QuestionSketch(input) else {
                            explanation = "没找到适合分享的问句关键词，仍可点箭头在本机查询。"
                            return
                        }
                        composing = false
                        preview = QuestionPreview(key: key, text: input, sketch: sketch)
                    } label: {
                        Label("AI", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 50, minHeight: 48)
                    }
                    .accessibilityLabel("预览给 AI 的关键词")
                    .accessibilityIdentifier("questions.preview")
                }
                HStack(alignment: .bottom, spacing: 4) {
                    TextField(history.isEmpty ? "输入想查的问题" : "继续追问…", text: $draft, axis: .vertical)
                        .focused($composing)
                        .lineLimit(1...4)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.leading, 16).padding(.vertical, 13)
                        .accessibilityIdentifier("questions.input")
                        .onChange(of: draft) { explanation = nil }
                    Button {
                        ask(input)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 35, weight: .medium))
                            .foregroundStyle(active ? FolioTheme.accent : Color.secondary.opacity(0.35))
                            .frame(width: 48, height: 48)
                            .contentShape(Rectangle())
                    }
                    .disabled(!active)
                    .buttonStyle(.plain)
                    .accessibilityLabel("在本机查询")
                    .accessibilityIdentifier("questions.send")
                }
                .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(FolioTheme.border) }
            }
            .padding(.horizontal, 16)
            if history.isEmpty && !composing {
                Text("对话只保留在本页，退出或隐藏金额后清空。")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: 672)
        .padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: .infinity).background(.regularMaterial)
    }

    private func ask(_ text: String) {
        guard let key, !conversation.busy, !text.isEmpty else { return }
        composing = false
        draft = ""
        explanation = nil
        read?.cancel()
        read = Task {
            guard !Task.isCancelled, key == self.key else { return }
            await conversation.ask(text, in: ledger)
        }
    }

    private func clear() {
        read?.cancel()
        read = nil
        composing = false
        draft = ""
        explanation = nil
        evidence = nil
        preview = nil
        // On a ledger update the plan closes its own editor before returning here.
        if hidden || phase != .active { funding = nil }
        conversation.clear()
    }
}

private struct QuestionSuggestions: View {
    let payday: Bool
    let ask: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "text.bubble.fill")
                    .font(.largeTitle)
                    .foregroundStyle(FolioTheme.accent.gradient)
                    .accessibilityHidden(true)
                Text("想了解哪笔钱？")
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("直接问自己的账本。金额在本机计算，可逐笔核对。")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4).padding(.top, 12)
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    example("这个月钱都花哪了？", "chart.pie.fill", "spending")
                    FolioDivider(inset: 54)
                    example(payday ? "发薪前每天还能花多少？" : "每天还能花多少？", "calendar", "available")
                    FolioDivider(inset: 54)
                    example("近 30 天小额消费有多少？", "cup.and.saucer.fill", "small")
                    FolioDivider(inset: 54)
                    example("下一笔账单什么时候到期？", "clock.fill", "due")
                    FolioDivider(inset: 54)
                    example("帮我做个资金计划", "slider.horizontal.3", "funding")
                    FolioDivider(inset: 54)
                    example("未来 90 天还款压力大吗？", "calendar.badge.clock", "outlook")
                    FolioDivider(inset: 54)
                    example("我的预算还剩多少？", "chart.bar.fill", "budget")
                    FolioDivider(inset: 54)
                    example("近期哪些订阅要续费？", "repeat", "subscriptions")
                }
            }
            NavigationLink(value: LedgerDestination.models) {
                Label("AI 与隐私", systemImage: "lock.shield")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 4).frame(minHeight: 40)
            }
            .accessibilityIdentifier("questions.settings")
        }
    }

    private func example(_ title: String, _ icon: String, _ id: String) -> some View {
        Button {
            ask(title)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(FolioTheme.accent)
                Text(title).font(.body).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 18).padding(.vertical, 15)
            .frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("questions.try.\(id)")
    }
}
