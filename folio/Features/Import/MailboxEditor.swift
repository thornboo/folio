import SwiftUI

struct MailboxEditor: View {
    let service: MailboxService
    let original: MailboxAccount?
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var provider: MailboxProvider
    @State private var login: String
    @State private var host: String
    @State private var port: String
    @State private var keyword: String
    @State private var sender: String
    @State private var secret = ""
    @State private var issue: String?
    @State private var verifying: Task<Void, Never>?

    init(service: MailboxService, original: MailboxAccount?) {
        self.service = service
        self.original = original
        _provider = State(initialValue: original?.provider ?? .qq)
        _login = State(initialValue: original?.login ?? "")
        _host = State(initialValue: original?.provider == .custom ? original?.host ?? "" : "")
        _port = State(initialValue: String(original?.port ?? 993))
        _keyword = State(initialValue: original?.keyword ?? "账单")
        _sender = State(initialValue: original?.sender ?? "")
    }

    private func account() throws -> MailboxAccount {
        guard let number = UInt16(provider == .custom ? port : "993") else { throw MailboxError.server }
        return try MailboxAccount(
            provider: provider, login: login, host: host, port: number, keyword: keyword, sender: sender)
    }

    private var canKeepSecret: Bool {
        guard let original, let draft = try? account() else { return false }
        return draft.sameLogin(as: original)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("邮箱类型", selection: $provider) {
                        ForEach(MailboxProvider.allCases, id: \.self) { item in
                            Text(item.name).tag(item)
                        }
                    }.pickerStyle(.segmented).accessibilityIdentifier("mailbox.provider")
                    if let server = provider.server {
                        LabeledContent("收件服务器", value: "\(server) · 993")
                    } else {
                        TextField("IMAP 服务器域名", text: $host)
                            .keyboardType(.URL).accessibilityIdentifier("mailbox.host")
                        LabeledContent("TLS 端口") {
                            TextField("993", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("mailbox.port")
                        }
                    }
                    TextField(provider == .custom ? "邮箱地址或登录名" : "完整邮箱地址", text: $login)
                        .keyboardType(.emailAddress).accessibilityIdentifier("mailbox.login")
                    SecureField(canKeepSecret ? "留空沿用已保存的授权码" : "客户端授权码或应用专用密码", text: $secret)
                        .accessibilityIdentifier("mailbox.secret")
                } footer: {
                    if provider == .custom {
                        Text("只支持连接时即启用 TLS 的 IMAP 服务器。请核实服务器域名，验证时会将登录名和密码发给它。")
                    } else {
                        Text("请先在\(provider.name)网页版开启 IMAP 服务，生成客户端授权码。请勿填写邮箱网页登录密码。")
                    }
                }
                Section {
                    LabeledContent("主题包含") {
                        TextField("账单", text: $keyword).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("mailbox.keyword")
                    }
                    TextField("仅限此发件人（选填完整邮箱地址）", text: $sender)
                        .keyboardType(.emailAddress).accessibilityIdentifier("mailbox.sender")
                } header: {
                    Text("收件箱筛选")
                } footer: {
                    Text("手动查找可留空发件人。开启自动同步需要填写完整发件人地址。授权码可能允许访问整个邮箱，建议使用独立账单邮箱。")
                    if original != nil {
                        Text("保存修改后，旧的同步授权和待处理邮件记录将移除。请重新开启同步并核对自动入账权限。")
                    }
                }
                Section {
                    Label("凭据保存在本机钥匙串", systemImage: "lock.shield")
                } footer: {
                    Text("验证只检查登录和收件箱只读访问，不下载邮件。仅设备解锁时可用，凭据不会进入账本备份。")
                }
            }
            .disabled(verifying != nil)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .navigationTitle(original == nil ? "添加邮箱" : "编辑邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .alert("未保存邮箱", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        clear()
                        dismiss()
                    }.accessibilityIdentifier("mailbox.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("验证并保存", action: save)
                        .disabled(verifying != nil || login.isEmpty || (secret.isEmpty && !canKeepSecret))
                        .accessibilityIdentifier("mailbox.save")
                }
            }
            .overlay {
                if verifying != nil {
                    ProgressView("正在验证只读连接").padding().background(.regularMaterial, in: Capsule())
                }
            }
            .onChange(of: [provider.rawValue, login, host, port]) {
                secret = ""
                issue = nil
            }
        }
        .interactiveDismissDisabled(verifying != nil)
        .onDisappear(perform: clear)
        .onChange(of: phase) {
            if phase == .background {
                clear()
                dismiss()
            }
        }
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .privacySensitive()
    }

    private func save() {
        guard phase == .active, verifying == nil else { return }
        issue = nil
        do {
            let draft = try account()
            let password = secret
            secret = ""
            ledger.mailSync.cancel()
            verifying = Task {
                defer { verifying = nil }
                do {
                    try await service.save(draft, secret: password, replacing: original)
                    if !Task.isCancelled { dismiss() }
                } catch {
                    if !Task.isCancelled { issue = MailboxError.message(error) }
                }
            }
        } catch { issue = MailboxError.message(error) }
    }

    private func clear() {
        verifying?.cancel()
        verifying = nil
        secret = ""
    }
}
