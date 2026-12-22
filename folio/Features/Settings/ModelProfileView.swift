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
                Text("测试和试用只用虚构内容。预览后确认发送会联网请求此服务，可能产生费用。")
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
                    Toggle(
                        "允许分享余额核对线索",
                        isOn: Binding(
                            get: { permission.allowsBalanceTopics == true },
                            set: { grant(permission.fields, balance: $0) }
                        )
                    )
                    .disabled(hidden)
                    .accessibilityIdentifier("models.balance.enable")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(FolioTheme.danger) }
            } header: {
                Text("分享范围")
            } footer: {
                if hidden {
                    Text("金额已隐藏，显示金额后才能修改分享范围。可以随时停用。")
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("同一时间仅启用一个服务。账本摘要不含商户、备注、账户和精确金额。")
                        if permission != nil {
                            Text("财务提醒可能透露资金缺口，问句关键词可能透露关注点。余额核对只分享线索类型、笔数和随机编号。每次发送都需确认。")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowBackground(FolioTheme.card)
            if let permission {
                Section {
                    if profile.endpoint.supportsReceiptImages {
                        Toggle(
                            "允许发送账单图片",
                            isOn: Binding(
                                get: { permission.allowsReceiptImages == true },
                                set: { grant(permission.fields, images: $0) }
                            )
                        )
                        .disabled(hidden)
                        .accessibilityIdentifier("models.images.enable")
                    } else {
                        Text("请使用支持识图的 DeepSeek Flash 并选择 Chat Completions 协议。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("图片识别")
                } footer: {
                    if profile.endpoint.supportsReceiptImages {
                        Text("请确认所选模型能识图。每批预览确认后逐张发送，每张占用一次请求。服务商能看到预览图中的金额、商户和其他未遮挡信息。此开关不授权自动入账。")
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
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

    private func grant(
        _ fields: ModelFields, financial: Bool? = nil, question: Bool? = nil, images: Bool? = nil, balance: Bool? = nil
    ) {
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
                    allowsQuestionTopics: question ?? permission?.allowsQuestionTopics,
                    allowsReceiptImages: images ?? permission?.allowsReceiptImages,
                    allowsBalanceTopics: balance ?? permission?.allowsBalanceTopics)))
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
