import SwiftUI

struct ModelSettingsView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @State private var adding = false
    @State private var changing = false
    @State private var error: String?
    @State private var retry = 0

    private var session: ModelSession { ledger.models }

    var body: some View {
        Group {
            if let settings = session.settings {
                List {
                    status(settings)
                    NavigationLink {
                        PrivacyPolicyView()
                    } label: {
                        Label("隐私政策与数据使用", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("models.privacy")
                    .listRowBackground(FolioTheme.card)
                    profiles(settings)
                    usage(settings)
                    if let error { Text(error).font(.footnote).foregroundStyle(FolioTheme.danger) }
                }
                .scrollContentBackground(.hidden)
                .folioCanvasBackground()
            } else if let error {
                ContentUnavailableView {
                    Label("暂时无法读取模型配置", systemImage: "lock")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { retry += 1 }
                }
            } else {
                ProgressView("正在读取本机配置")
            }
        }
        .navigationTitle("AI 与隐私")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) { await reload() }
        .onChange(of: phase) {
            if phase == .active { retry += 1 }
        }
        .sheet(isPresented: $adding) { ModelEditor(profile: nil) }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
    }

    private func status(_ settings: ModelPreferences) -> some View {
        let current = ledger.modelBinding.flatMap { settings.active(in: $0) }
        return Section {
            HStack(spacing: 14) {
                FolioIconBadge(
                    symbol: current == nil ? "lock.shield.fill" : "checkmark.shield.fill",
                    color: FolioTheme.accent, size: 44)
                VStack(alignment: .leading, spacing: 6) {
                    Text(current == nil ? "仅在本机整理" : "每次发送前确认")
                        .font(.headline).accessibilityIdentifier("models.status")
                    Text(guidance(settings, current: current))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
            if current != nil {
                Button("停用外部账单分析", role: .destructive) { change(.permission(nil)) }
                    .accessibilityIdentifier("models.disable")
                    .disabled(changing)
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func guidance(_ settings: ModelPreferences, current: ModelProfile?) -> String {
        if settings.profiles.isEmpty {
            return "记账、自动核对和问答都能离线使用。添加服务后，可先预览虚构账单再决定是否发送。"
        }
        if settings.month.remainingRequests == 0 {
            return "本月发送次数已用完。本机整理仍可使用，可在下方调整请求上限。"
        }
        guard current != nil else {
            return "服务已保存在本机。如需分析本账本，请选择服务并打开「允许用于本账本」。"
        }
        return "发送前需要逐次确认。图片识别另需授权，服务是否支持所选模型以实际请求为准。"
    }

    private func profiles(_ settings: ModelPreferences) -> some View {
        Section {
            ForEach(settings.profiles) { profile in
                NavigationLink {
                    ModelProfileView(profile: profile)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        if let binding = ledger.modelBinding, settings.active(in: binding)?.id == profile.id {
                            Label("当前账本", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.medium)).foregroundStyle(FolioTheme.positive)
                        }
                        ModelDestinationLabel(profile: profile)
                    }
                }
                .accessibilityIdentifier("models.profile.\(profile.id.uuidString)")
            }
            if settings.profiles.count < 8 {
                Button {
                    adding = true
                } label: {
                    Label("添加模型服务", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("models.add")
            }
        } header: {
            Text("模型服务")
        } footer: {
            Text("地址和密钥仅保存在本机钥匙串，不随账本备份。每个服务都需要单独设置分享权限。")
        }
        .listRowBackground(FolioTheme.card)
    }

    private func usage(_ settings: ModelPreferences) -> some View {
        let month = settings.month
        return Section {
            LabeledContent("本月已占用", value: "\(month.attempts) / \(month.limit) 次")
                .monospacedDigit().accessibilityIdentifier("models.attempts")
            Picker(
                "每月请求上限",
                selection: Binding(
                    get: { month.limit }, set: { change(.limit($0)) }
                )
            ) {
                ForEach([1, 5, 10, 30, 50, 100, 300, 1000], id: \.self) { value in
                    Text("\(value) 次").tag(value)
                }
            }
            .disabled(changing)
            .accessibilityIdentifier("models.limit")
            if month.measured > 0 {
                LabeledContent("已报告的 token", value: "输入 \(month.input) · 输出 \(month.output)")
                    .font(.subheadline).monospacedDigit()
            }
            if month.unknown > 0 {
                LabeledContent("用量未知", value: "\(month.unknown) 次").foregroundStyle(.secondary)
            }
        } header: {
            Text("本机用量")
        } footer: {
            Text("所有服务共用上限，按北京时间每月重置。测试、超时和中断也可能占用次数。调用可能收费，实际用量和费用以服务商账单为准。")
        }
        .listRowBackground(FolioTheme.card)
    }

    private func reload() async {
        guard phase == .active else { return }
        do {
            error = nil
            try await session.reload()
        } catch {
            if !Task.isCancelled { self.error = RemoteModelError.message(for: error) }
        }
    }

    private func change(_ edit: ModelVault.Edit) {
        guard !changing else { return }
        changing = true
        error = nil
        Task {
            defer { changing = false }
            do { try await session.edit(edit) } catch { self.error = RemoteModelError.message(for: error) }
        }
    }
}
