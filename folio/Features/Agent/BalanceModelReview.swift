import SwiftUI

extension BalanceSuggestion {
    fileprivate var modelSignal: BalanceSignal { BalanceSignal(kind: kind, count: count) }
}

extension BalanceSignal {
    fileprivate var label: String {
        switch kind {
        case .missing: "可能漏记"
        case .duplicate: "可能重复"
        case .amountMismatch: "金额可能有误"
        case .combination: "多笔合计"
        }
    }
}

/// Only this view knows how anonymous picks map back to the local checklist.
struct BalanceModelReview: View {
    let snapshot: LedgerSnapshot
    let checkID: String
    let suggestions: [BalanceSuggestion]
    @Binding var rankedIDs: [String]
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @AppStorage("maskAmounts") private var hidden = false
    @State private var showing = false
    @State private var owner: UUID?
    @State private var submission: Task<Void, Never>?
    @State private var failure: String?
    @State private var needsPermission = false

    private var session: ModelSession { ledger.models }
    private var visible: Bool {
        guard phase == .active, !hidden, !ledger.saving, case .ready(let current) = ledger.state else { return false }
        return current.revision == snapshot.revision
    }
    private var signals: Set<BalanceSignal> { Set(suggestions.map(\.modelSignal)) }

    var body: some View {
        Group {
            if !rankedIDs.isEmpty {
                Button("已按 AI 建议排序，恢复本机顺序") { rankedIDs = [] }
                    .accessibilityIdentifier("balance.ai.reset")
            } else if signals.count >= 2 {
                Button("AI 辅助排序", systemImage: "sparkles") { showing = true }
                    .disabled(!visible)
                    .accessibilityIdentifier("balance.ai.preview")
            }
        }
        .sheet(isPresented: $showing, onDismiss: discard) {
            NavigationStack {
                preview
                    .navigationTitle("AI 辅助排序")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(submission == nil ? "关闭" : "取消") { close() }
                        }
                    }
                    .task { await prepare() }
            }
            .privacySensitive().opacity(visible ? 1 : 0).accessibilityHidden(!visible)
        }
        .onChange(of: checkID) { invalidate() }
        .onChange(of: snapshot.revision) { invalidate() }
        .onChange(of: visible) { if !visible { invalidate() } }
        .onDisappear { discard() }
    }

    @ViewBuilder private var preview: some View {
        if let failure {
            ContentUnavailableView("保留本机排序", systemImage: "exclamationmark.circle", description: Text(failure))
        } else if needsPermission {
            ContentUnavailableView {
                Label("仅在本机核对", systemImage: "lock.shield")
            } description: {
                Text("如需 AI 排序，请在模型服务中打开「允许用于本账本」和「允许分享余额核对线索」。每次发送前仍需确认。")
            } actions: {
                NavigationLink("AI 与隐私") { ModelSettingsView() }
            }
        } else if let owner, !session.owns(owner, in: ledger) {
            ContentUnavailableView("预览已失效", systemImage: "clock.arrow.circlepath")
        } else if submission != nil {
            ProgressView("正在等待排序，取消后不会重试")
        } else if let item = session.preview, item.id == owner, let month = session.settings?.month {
            List {
                Section("仅发往此服务") { ModelDestinationLabel(profile: item.profile) }
                Section {
                    ForEach(item.prompt.choices) { choice in
                        if let hint = choice.balance {
                            LabeledContent(hint.label, value: "\(hint.count) 笔")
                        }
                    }
                    DisclosureGroup("查看发送原文") {
                        Text(verbatim: item.prompt.query.instruction)
                        Text(verbatim: item.prompt.query.payload).accessibilityIdentifier("balance.ai.payload")
                    }
                    .font(.footnote.monospaced())
                } header: {
                    Text("本次分享的线索")
                } footer: {
                    Text("同类型且笔数相同的线索合并展示。服务商可能保留类型、笔数和随机编号。金额、账户和流水明细留在本机。模型只调整查看顺序。")
                }
                Section {
                    Button("仅发送这一次") { send(item.id) }
                        .disabled(month.attempts >= month.limit)
                        .accessibilityIdentifier("balance.ai.send")
                } footer: {
                    Text(
                        month.attempts < month.limit
                            ? "本月已占用 \(month.attempts) / \(month.limit) 次 · 本次可能计费" : "本月请求次数已用完"
                    )
                }
            }
        } else {
            ProgressView("正在准备预览")
        }
    }

    private func prepare() async {
        guard visible, owner == nil else { return }
        failure = nil
        needsPermission = false
        do {
            try await session.reload()
            guard showing, visible, !Task.isCancelled else { return }
            try session.prepareBalance(in: ledger, revision: snapshot.revision, signals: signals)
            owner = session.preview?.id
        } catch RemoteModelError.privacy {
            needsPermission = true
        } catch {
            if !Task.isCancelled { failure = RemoteModelError.message(for: error) }
        }
    }

    private func send(_ id: UUID) {
        guard showing, visible, owner == id, submission == nil else { return }
        submission = Task {
            defer { if owner == id { submission = nil } }
            do {
                try Task.checkCancellation()
                try await session.send(id, in: ledger)
                guard !Task.isCancelled, showing, visible, owner == id, session.owns(id, in: ledger),
                    let picks = session.result?.choices.compactMap(\.balance), !picks.isEmpty
                else { throw RemoteModelError.changed }
                let first = picks.flatMap { pick in suggestions.filter { $0.modelSignal == pick } }
                rankedIDs = (first + suggestions.filter { !picks.contains($0.modelSignal) }).map(\.id)
                close()
            } catch {
                if !Task.isCancelled && owner == id { failure = RemoteModelError.message(for: error) }
            }
        }
    }

    private func invalidate() {
        rankedIDs = []
        close()
    }

    private func close() {
        discard()
        showing = false
    }

    private func discard() {
        submission?.cancel()
        submission = nil
        session.discard(owner)
        owner = nil
    }
}
