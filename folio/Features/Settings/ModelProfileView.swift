import SwiftUI

struct ModelProfileView: View {
    let profile: ModelProfile
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @AppStorage("maskAmounts") private var hidden = false
    @State private var editing = false
    @State private var deleting = false
    @State private var changing = false
    @State private var error: String?

    private var permission: ModelPermission? {
        guard let current = ledger.models.settings?.permission,
            current.binding == ledger.modelBinding, current.profileID == profile.id
        else { return nil }
        return current
    }

    var body: some View {
        List {
            Section {
                ModelDestinationLabel(profile: profile)
                Label("密钥已存入本机钥匙串", systemImage: "key.fill")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("编辑地址、模型与密钥") { editing = true }
                    .accessibilityIdentifier("models.edit")
            }
            .listRowBackground(FolioTheme.card)
            Section {
                NavigationLink {
                    ModelRequestView(mode: .connection(profile.id))
                } label: {
                    Label("测试连接", systemImage: "antenna.radiowaves.left.and.right")
                }
                .accessibilityIdentifier("models.probe")
                NavigationLink {
                    ModelRequestView(mode: .example(profile.id))
                } label: {
                    Label("用虚构账单试用", systemImage: "square.stack.3d.up")
                }
                .accessibilityIdentifier("models.example")
            } footer: {
                Text("测试和试用都不会发送你的账单。点开可以先预览，再决定是否调用。")
            }
            .listRowBackground(FolioTheme.card)
            Section {
                Toggle(
                    "允许用于本账本",
                    isOn: Binding(
                        get: { permission != nil },
                        set: { $0 ? grant(.counts) : change(.permission(nil)) }
                    )
                )
                .disabled(hidden && permission == nil)
                .accessibilityIdentifier("models.enable")
                if let permission {
                    ModelFieldToggles(allowed: .allowed, selected: permission.fields) { grant($0) }
                        .disabled(hidden)
                    Toggle(
                        "允许分享财务提醒类型",
                        isOn: Binding(
                            get: { permission.allowsFinancialTopics == true },
                            set: { grant(permission.fields, financial: $0) }
                        )
                    )
                    .disabled(hidden)
                    .accessibilityIdentifier("models.finance.enable")
                    Toggle(
                        "允许分享问句关键词",
                        isOn: Binding(
                            get: { permission.allowsQuestionTopics == true },
                            set: { grant(permission.fields, question: $0) }
                        )
                    )
                    .disabled(hidden)
                    .accessibilityIdentifier("models.question.enable")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(FolioTheme.danger) }
            } header: {
                Text("分享范围")
            } footer: {
                if hidden {
                    Text("金额已隐藏，显示金额后才能修改分享范围。可以随时停用。")
                } else {
                    Text("同一时间仅启用一个服务。每次发送前可进一步缩小范围。商户名、备注、账户、订单号和精确金额始终留在本机。")
                    if permission != nil {
                        Text("财务提醒类型会透露你是否存在资金缺口等情况。仅在「财务分析」中逐次确认后发送，本机预警无需开启。")
                        Text("关键词会透露你关注的主题。确认后只发送预览中的关键词和意图选项，原句与账本留在本机。")
                    }
                }
            }
            .listRowBackground(FolioTheme.card)
            Section {
                Button("删除服务与密钥", role: .destructive) { deleting = true }
                    .accessibilityIdentifier("models.delete")
            }
            .listRowBackground(FolioTheme.card)
        }
        .disabled(changing)
        .scrollContentBackground(.hidden).folioCanvasBackground()
        .navigationTitle("模型服务").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editing) { ModelEditor(profile: profile) }
        .confirmationDialog("删除模型服务？", isPresented: $deleting, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) { change(.delete(profile.id)) }
        } message: {
            Text("本机保存的这把密钥与分享许可会一并删除。服务商处的密钥仍需你自行撤销。")
        }
        .onChange(of: ledger.models.settings?.version) {
            if let settings = ledger.models.settings, !settings.profiles.contains(profile) { dismiss() }
        }
        .privacySensitive().opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
    }

    private func grant(_ fields: ModelFields, financial: Bool? = nil, question: Bool? = nil) {
        guard case .ready(let snapshot) = ledger.state,
            let scope = try? ledger.reviewWorkspace(for: snapshot.revision)
        else {
            error = RemoteModelError.message(for: RemoteModelError.changed)
            return
        }
        change(
            .permission(
                ModelPermission(
                    profileID: profile.id, binding: scope.binding, fields: fields,
                    allowsFinancialTopics: financial ?? permission?.allowsFinancialTopics,
                    allowsQuestionTopics: question ?? permission?.allowsQuestionTopics)))
    }

    private func change(_ edit: ModelVault.Edit) {
        guard !changing else { return }
        changing = true
        error = nil
        Task {
            defer { changing = false }
            do { try await ledger.models.edit(edit) } catch { self.error = RemoteModelError.message(for: error) }
        }
    }
}
