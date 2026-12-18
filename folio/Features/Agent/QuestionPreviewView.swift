import SwiftUI

/// The sentence is held by this local sheet only. ModelSession receives the
/// vocabulary sketch and never takes a String supplied by the user.
struct QuestionPreview: Identifiable {
    let id = UUID()
    let key: FinancialAnalysis.Key
    let text: String
    let sketch: QuestionSketch
}

struct QuestionPreviewView: View {
    let item: QuestionPreview
    let answered: (UUID) async -> Bool
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var owner: UUID?
    @State private var submission: Task<Void, Never>?
    @State private var failure: String?

    private var session: ModelSession { ledger.models }
    private var visible: Bool { phase == .active && item.key == ledger.analysisKey }

    var body: some View {
        Group {
            if !visible {
                Color.clear
            } else if let failure {
                ContentUnavailableView {
                    Label("未取得可用结果", systemImage: "exclamationmark.bubble")
                } description: {
                    Text(failure)
                } actions: {
                    Button("返回本机查询") { finish() }
                }
                .accessibilityIdentifier("questions.preview.error")
            } else if let owner, !session.owns(owner, in: ledger) {
                ContentUnavailableView("预览已失效", systemImage: "clock.arrow.circlepath")
            } else if submission != nil {
                ProgressView("等待模型识别问题")
            } else if let preview = session.preview, preview.id == owner, let settings = session.settings {
                disclosure(preview, settings.month)
            } else {
                ProgressView("正在准备预览")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .folioCanvasBackground()
        .navigationTitle("AI 辅助提问")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(submission == nil ? "关闭" : "取消") { finish() }
                    .accessibilityIdentifier("questions.preview.close")
            }
        }
        .task {
            guard owner == nil, visible, !Task.isCancelled else { return }
            do {
                try session.prepareQuestion(in: ledger, sketch: item.sketch)
                owner = session.preview?.id
            } catch {
                failure = RemoteModelError.message(for: error)
            }
        }
        .onChange(of: visible) { if !visible { finish() } }
        .onDisappear { discard() }
        .privacySensitive()
        .accessibilityHidden(!visible)
    }

    private func disclosure(_ preview: ModelPreview, _ month: ModelMonth) -> some View {
        List {
            Section {
                ModelDestinationLabel(profile: preview.profile)
            } header: {
                Text("仅发往此服务")
            } footer: {
                Text("服务商可能保留收到的内容。关键词会透露你的关注点。")
            }
            .listRowBackground(FolioTheme.card)
            Section {
                Text(item.sketch.words.joined(separator: " · "))
                    .font(.headline)
                    .accessibilityIdentifier("questions.preview.words")
            } header: {
                Text("本次识别出的关键词")
            } footer: {
                Text("只分享上面的固定词语和通用问题选项。原句、对话和账本明细留在本机。模型只能选一个问题类型，金额由 folio 核算。")
            }
            .listRowBackground(FolioTheme.card)
            Section {
                DisclosureGroup("查看发送原文") {
                    Text(verbatim: preview.prompt.query.instruction)
                    Text(verbatim: preview.prompt.query.payload)
                        .accessibilityIdentifier("questions.preview.payload")
                }
                .font(.footnote.monospaced())
            } footer: {
                Text("请求另含模型名、协议参数及认证信息，密钥不会放入提示。")
            }
            .listRowBackground(FolioTheme.card)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Text(month.attempts < month.limit ? "本月已占用 \(month.attempts) / \(month.limit) 次 · 本次可能计费" : "本月请求次数已用完")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    submit(preview.id)
                } label: {
                    Text("仅发送这一次").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(month.attempts >= month.limit || !preview.prompt.canClassifyQuestion)
                .accessibilityIdentifier("questions.preview.send")
            }
            .frame(maxWidth: 640).padding(.horizontal, 18).padding(.vertical, 10)
            .frame(maxWidth: .infinity).background(.regularMaterial)
        }
    }

    private func submit(_ id: UUID) {
        guard visible, id == owner, submission == nil else { return }
        submission = Task {
            defer { submission = nil }
            do {
                try Task.checkCancellation()
                try await session.send(id, in: ledger)
                guard !Task.isCancelled, visible, session.owns(id, in: ledger), await answered(id) else {
                    throw RemoteModelError.changed
                }
                dismiss()
            } catch {
                if !Task.isCancelled && visible { failure = RemoteModelError.message(for: error) }
            }
        }
    }

    private func discard() {
        submission?.cancel()
        session.discard(owner)
    }

    private func finish() {
        discard()
        dismiss()
    }
}
