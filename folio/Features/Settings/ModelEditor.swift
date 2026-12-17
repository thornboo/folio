import SwiftUI

private enum ServicePreset: String, CaseIterable {
    case deepSeek = "DeepSeek"
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case google = "Google Gemini"

    var wire: ModelWire {
        switch self {
        case .deepSeek: .chat
        case .openAI: .responses
        case .anthropic: .messages
        case .google: .gemini
        }
    }

    var base: String {
        switch self {
        case .deepSeek: "https://api.deepseek.com"
        case .openAI: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .google: "https://generativelanguage.googleapis.com/v1beta"
        }
    }
}

struct ModelEditor: View {
    let profile: ModelProfile?
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var wire: ModelWire
    @State private var address: String
    @State private var model: String
    @State private var key = ""
    @State private var choosingPreset = false
    @State private var saving = false
    @State private var error: String?
    @FocusState private var editing: Bool

    init(profile: ModelProfile?) {
        self.profile = profile
        _wire = State(initialValue: profile?.endpoint.wire ?? .chat)
        _address = State(initialValue: profile?.endpoint.baseURL ?? "")
        _model = State(initialValue: profile?.endpoint.model ?? "")
    }

    private var endpoint: ModelEndpoint? {
        try? ModelEndpoint(wire: wire, baseURL: address, model: model)
    }

    private var keepsKey: Bool {
        guard let old = profile?.endpoint, let endpoint else { return false }
        return old.url == endpoint.url && old.wire == endpoint.wire
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        choosingPreset = true
                    } label: {
                        HStack {
                            Label("填入服务商预设", systemImage: "wand.and.stars")
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("models.preset")
                    .confirmationDialog("选择服务商", isPresented: $choosingPreset, titleVisibility: .visible) {
                        ForEach(ServicePreset.allCases, id: \.self) { preset in
                            Button(preset.rawValue) {
                                editing = false
                                key = ""
                                wire = preset.wire
                                address = preset.base
                                model = preset == .deepSeek ? "deepseek-flash" : ""
                                error = nil
                            }
                        }
                    }
                    Picker("接口协议", selection: $wire) {
                        ForEach(ModelWire.allCases, id: \.self) { wire in Text(wire.name).tag(wire) }
                    }
                    .accessibilityIdentifier("models.protocol")
                } footer: {
                    Text("支持官方服务和兼容网关。也可以直接填写自定义地址和模型名称。")
                }
                Section {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("API 地址").font(.subheadline.weight(.medium))
                        TextField("https://…/v1", text: $address)
                            .keyboardType(.URL).accessibilityIdentifier("models.address")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("模型名称").font(.subheadline.weight(.medium))
                        TextField("服务商提供的模型 ID", text: $model)
                            .keyboardType(.asciiCapable).accessibilityIdentifier("models.name")
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("API Key").font(.subheadline.weight(.medium))
                        SecureField(keepsKey ? "留空保留已保存的密钥" : "输入 API Key", text: $key)
                            .textContentType(nil).keyboardType(.asciiCapable)
                            .accessibilityLabel("API Key")
                            .accessibilityIdentifier("models.key")
                    }
                } footer: {
                    Text("仅支持 HTTPS。不要把密钥写在地址中。更改地址或协议后需要重新输入密钥。")
                }
                .focused($editing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                if let endpoint {
                    Section {
                        Text(verbatim: endpoint.url.absoluteString)
                            .font(.footnote.monospaced()).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("models.destination")
                    } header: {
                        Text("实际请求地址")
                    } footer: {
                        Text("只向你信任的地址发送。保存不会联网，修改配置后需要重新允许分享。")
                    }
                }
                if let error {
                    Text(error).font(.subheadline).foregroundStyle(FolioTheme.danger)
                        .accessibilityIdentifier("models.editor.error")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden).folioCanvasBackground()
            .navigationTitle(profile == nil ? "添加模型服务" : "编辑模型服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(saving || address.isEmpty || model.isEmpty || (!keepsKey && key.isEmpty))
                        .accessibilityIdentifier("models.save")
                }
            }
            .disabled(saving)
            .onChange(of: wire) {
                key = ""
                error = nil
            }
            .onChange(of: address) {
                key = ""
                error = nil
            }
            .onChange(of: model) { if wire == .gemini { key = "" } }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: phase) {
            if phase != .active {
                key = ""
                editing = false
            }
        }
        .onDisappear { key = "" }
        .privacySensitive().opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
    }

    private func save() {
        guard !saving, phase == .active else { return }
        saving = true
        editing = false
        Task {
            defer { saving = false }
            do {
                let target = try ModelEndpoint(wire: wire, baseURL: address, model: model)
                guard phase == .active else { return }
                try await ledger.models.edit(.save(id: profile?.id, endpoint: target, key: key))
                key = ""
                dismiss()
            } catch {
                self.error = RemoteModelError.message(for: error)
            }
        }
    }
}
