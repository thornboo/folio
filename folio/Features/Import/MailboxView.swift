import SwiftUI

struct MailboxView: View {
    private struct Search {
        let service: MailboxService
        let account: MailboxAccount
        let result: MailboxSearch
    }

    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var service: MailboxService?
    @State private var accounts: [MailboxAccount] = []
    @State private var search: Search?
    @State private var editing: MailboxAccount?
    @State private var managing = false
    @State private var deleting: MailboxAccount?
    @State private var editor = false
    @State private var confirming = false
    @State private var work: Task<Void, Never>?
    @State private var status = ""
    @State private var issue: String?
    let preview: (MailBill, Bool) -> Void

    var body: some View {
        NavigationStack {
            List {
                if let search {
                    messages(search)
                } else {
                    mailboxes
                }
                if service == nil && work == nil { Button("重试", action: reload) }
            }
            .disabled(work != nil)
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .navigationTitle(search == nil ? "账单邮箱" : "查找结果")
            .navigationBarTitleDisplayMode(.inline)
            .alert("邮箱操作未完成", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(search == nil ? "关闭" : "返回") {
                        stop()
                        if search == nil { dismiss() } else { search = nil }
                    }.accessibilityIdentifier("mailbox.back")
                }
            }
            .overlay {
                if work != nil {
                    ProgressView(status).padding(18).background(
                        .regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .confirmationDialog("管理邮箱", isPresented: $managing, titleVisibility: .visible, presenting: editing) {
                account in
                Button("编辑邮箱") { editor = true }
                Button("移除邮箱", role: .destructive) {
                    deleting = account
                    confirming = true
                }
                Button("取消", role: .cancel) {}
            } message: { account in
                Text(account.maskedLogin)
            }
            .alert("移除这个邮箱？", isPresented: $confirming, presenting: deleting) { account in
                Button("移除邮箱", role: .destructive) {
                    guard let service else { return }
                    ledger.mailSync.cancel()
                    run("正在移除") {
                        try await service.remove(account)
                        accounts = try await service.accounts()
                        try ledger.mailSync.prune(to: accounts, in: ledger)
                    }
                }.accessibilityIdentifier("mailbox.confirmRemove")
                Button("取消", role: .cancel) {}
            } message: { account in
                Text("移除 \(account.maskedLogin) 的本机凭据、同步授权和待处理邮件记录。原邮件和已导入的账单会保留。如需撤销授权码，请前往邮箱设置。")
            }
            .sheet(isPresented: $editor, onDismiss: reload) {
                if let service { MailboxEditor(service: service, original: editing) }
            }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onAppear(perform: reload)
        .onChange(of: phase) {
            if phase == .background {
                stop()
                editor = false
                search = nil
                accounts = []
                editing = nil
                deleting = nil
                dismiss()
            }
        }
        .onDisappear(perform: stop)
    }

    @ViewBuilder private var mailboxes: some View {
        Section {
            if let service {
                ForEach(accounts) { account in
                    HStack {
                        Button {
                            find(service, account: account)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(account.maskedLogin).font(.headline).foregroundStyle(.primary)
                                Text("\(account.provider.name) · \(account.keyword)").font(.caption).foregroundStyle(
                                    .secondary)
                                if !account.sender.isEmpty {
                                    Text(account.sender).font(.caption).foregroundStyle(.secondary)
                                }
                                Text("查找账单").font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("mailbox.find")
                        Button {
                            editing = account
                            managing = true
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 44, minHeight: 44)
                        }.buttonStyle(.borderless).accessibilityLabel("管理邮箱").accessibilityIdentifier("mailbox.manage")
                    }
                    NavigationLink {
                        MailSyncSettings(account: account)
                    } label: {
                        let track = ledger.mailSync.track(account)
                        LabeledContent("自动同步", value: track.issue != nil ? "需要检查" : track.enabled ? "已开启" : "未开启")
                    }.accessibilityIdentifier("mailbox.syncSettings")
                }
                Button {
                    editing = nil
                    editor = true
                } label: {
                    Label("添加邮箱", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("mailbox.add")
            }
        } header: {
            Text("QQ 邮箱 · 163 邮箱 · 自定义 IMAP")
        } footer: {
            Text("邮箱适合补充银行月结单或主动申请的账单。支付宝、微信等账单可直接从支付 App 导出后分享给 folio，无需绑定邮箱。")
        }
        #if DEBUG
            Section {
                Button {
                    find(.example(), account: nil)
                } label: {
                    Label("试用模拟邮箱", systemImage: "tray.full")
                }.accessibilityIdentifier("mailbox.example")
            } footer: {
                Text("用虚构邮件体验筛选和解析，不连接邮箱，也不写入账本。")
            }
        #endif
        Section {
            Label("只读访问收件箱", systemImage: "lock.shield")
            Text("手动查找近 30 天的邮件，最多核对最新 20 封的邮件头，点开才下载正文和附件。自动同步需单独开启。folio 不标已读、不删除、不转发。")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func messages(_ search: Search) -> some View {
        let result = search.result
        Section {
            if result.messages.isEmpty {
                Text("没有符合条件的账单").foregroundStyle(.secondary)
            }
            ForEach(result.messages) { message in
                Button {
                    run("正在读取所选邮件") {
                        let bill = try await search.service.read(message)
                        try Task.checkCancellation()
                        guard phase == .active,
                            search.service.isExample || search.service.binding == ledger.modelBinding
                        else { throw MailboxError.stale }
                        preview(bill, search.service.isExample)
                        dismiss()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(verbatim: message.subject).font(.headline).foregroundStyle(.primary).lineLimit(2)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        }
                        Text(verbatim: message.sender).font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            if let date = message.date { Text(date, style: .date) }
                            Text(ByteCountFormatter.string(fromByteCount: Int64(message.size), countStyle: .file))
                            if !message.readable { Text("超过 24 MB") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!message.readable).accessibilityIdentifier(
                    "mailbox.message.\(message.id)")
            }
        } header: {
            Text(search.service.isExample ? "模拟邮箱 · 只读" : search.account.maskedLogin)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("检查 \(result.examined) 封邮件头，符合条件 \(result.messages.count) 封。")
                if result.total > result.examined { Text("服务器返回 \(result.total) 封，仅检查最新的邮件。可缩小筛选范围后重试。") }
                if search.service.isExample {
                    Text("已排除一封验证码邮件。点选账单可预览解析结果，试用不会写入账本。")
                } else {
                    Text("点选后在本机解析。请核实发件人和原始邮件，确认前不会入账。")
                }
            }
        }
    }

    private func find(_ service: MailboxService, account: MailboxAccount?) {
        run("正在筛选邮件头") {
            let list = try await service.accounts()
            guard let selected = account ?? list.first else { throw MailboxError.stale }
            let result = try await service.search(selected)
            try Task.checkCancellation()
            guard phase == .active, service.isExample || service.binding == ledger.modelBinding else {
                throw MailboxError.stale
            }
            search = Search(service: service, account: selected, result: result)
        }
    }

    private func reload() {
        guard phase == .active, search == nil else { return }
        run("正在读取本机配置") {
            let current = try ledger.mailboxService()
            let list = try await current.accounts()
            try Task.checkCancellation()
            service = current
            accounts = list
            try ledger.mailSync.prune(to: list, in: ledger)
        }
    }

    private func run(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        issue = nil
        status = message
        work = Task {
            do { try await operation() } catch { if !Task.isCancelled { issue = MailboxError.message(error) } }
            if !Task.isCancelled { work = nil }
        }
    }

    private func stop() {
        work?.cancel()
        work = nil
        issue = nil
    }
}
