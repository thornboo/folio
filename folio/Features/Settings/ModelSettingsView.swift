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
                    Text(
                        current == nil
                            ? "记账、自动核对和问答都能离线使用。添加服务后，可用虚构账单试一试。"
                            : "AI 建议、提醒排序和辅助提问逐次确认。图片识别需另开权限，预览并确认后才发送这一批图片。"
                    )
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
