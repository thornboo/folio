import SwiftUI
import UniformTypeIdentifiers

struct MailBillView: View {
    private struct Preview {
        let bill: MailBill
        let sample: Bool
        var item: MailQueueItem?
    }

    @Environment(\.scenePhase) private var phase
    @Environment(LedgerSession.self) private var ledger
    @State private var preview: Preview?
    @State private var picker = false
    @State private var mailbox = false
    @State private var reading: Task<Void, Never>?
    @State private var issue: String?
    @State private var removing: MailQueueItem?
    @State private var labels = [UUID: String]()
    let review: ([StatementDocument], MailQueueItem?) -> Void

    var body: some View {
        List {
            if let preview {
                if let item = preview.item {
                    Section {
                        Label("已从邮箱读取", systemImage: "envelope.open")
                        Button("标为已处理") { removing = item }
                    } footer: {
                        Text("仅从本机待处理列表移除。查看摘要无需入账，核对完整明细后会自动移除。")
                    }
                }
                if preview.sample {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("虚构示例 · 仅供预览", systemImage: "eye")
                                .font(.headline).foregroundStyle(FolioTheme.accent)
                                .accessibilityIdentifier("mail.sampleNotice")
                            Text(preview.bill.hasDetails ? "两份记录里的咖啡只算一次，加上公交费共 ¥20.00。" : "这封邮件只有还款摘要，不会重复计入消费。")
                                .font(.subheadline)
                        }
                    }
                }
                let parts = preview.bill.parts
                ForEach(parts.indices, id: \.self) { index in
                    details(parts[index], at: index, in: preview)
                }
                if !preview.sample && preview.bill.hasDetails {
                    Section {
                        Button(preview.bill.needsAttention ? "只核对已识别的明细" : "继续核对明细") {
                            let partial =
                                preview.bill.needsAttention
                                || preview.bill.documents.contains(where: \.requiresManualReview)
                            review(preview.bill.documents, partial ? nil : preview.item)
                        }
                        .font(.headline).accessibilityIdentifier("mail.review")
                    } footer: {
                        Text("请先核实邮件来源。下一步会匹配账户、查重并显示待确认项，你确认后才会写入账本。")
                    }
                }
            } else if reading == nil {
                if let error = ledger.mailSync.warning { Text(error).foregroundStyle(FolioTheme.danger) }
                if !ledger.mailSync.pending.isEmpty { inbox }
                Section {
                    Button {
                        mailbox = true
                    } label: {
                        Label("从邮箱查找", systemImage: "tray.full")
                    }.accessibilityIdentifier("mail.mailbox")
                } footer: {
                    Text("适合银行月结单和主动申请发送到邮箱的账单。支付 App 内的流水可直接导出并分享到 folio。")
                }
                Section {
                    Button(action: choose) {
                        Label("选择邮件文件", systemImage: "envelope.open")
                    }.accessibilityIdentifier("mail.choose")
                    #if DEBUG
                        Button {
                            guard let url = Bundle.main.url(forResource: "05-bill", withExtension: "eml") else {
                                issue = "没有找到示例邮件。"
                                return
                            }
                            read(url, sample: true)
                        } label: {
                            Label("试用虚构邮件", systemImage: "doc.text.magnifyingglass")
                        }.accessibilityIdentifier("mail.sample")
                    #endif
                } footer: {
                    Text("一次选择一封 .eml 邮件，最多 24 MB。支持正文表格、还款摘要、CSV、TSV、XLSX、文字 PDF 和 ZIP。加密附件需手动解锁并核对。")
                }
                Section {
                    Label("只在本机解析", systemImage: "lock.shield")
                    Text("本地文件无需登录邮箱。folio 不会打开邮件里的链接、加载远程图片或把邮件发给 AI。退出预览后不保留邮件原文。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if reading != nil { ProgressView("正在本机解析") }
            if preview == nil, let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
        }
        .disabled(reading != nil)
        .navigationTitle("邮件账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let preview {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(preview.sample ? "结束试用" : "重选", action: reset)
                        .accessibilityIdentifier("mail.reset")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .folioCanvasBackground()
        .privacySensitive()
        .alert(
            "邮件操作未完成",
            isPresented: Binding(get: { preview != nil && issue != nil }, set: { if !$0 { issue = nil } })
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
        .confirmationDialog(
            "从待处理邮件中移除？",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { item in
            Button("移除待办", role: .destructive) {
                do {
                    try ledger.mailSync.dismiss(item, in: ledger)
                    reset()
                } catch { issue = MailboxError.message(error) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("不会删除原邮件或修改账本。以后仍可手动查找。")
        }
        .sheet(isPresented: $mailbox) {
            AmountVisibilityGate {
                MailboxView { bill, sample in
                    issue = nil
                    preview = Preview(bill: bill, sample: sample)
                }
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [UTType(filenameExtension: "eml") ?? .emailMessage]) {
            result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { issue = ImportError.access.errorDescription }
            }
        }
        .onChange(of: phase) { if phase == .background { reset() } }
        .onDisappear(perform: reset)
    }

    private var inbox: some View {
        Section {
            ForEach(ledger.mailSync.pending) { item in
                HStack(spacing: 10) {
                    Button {
                        run(sample: false, item: item) {
                            let service = try ledger.mailboxService()
                            let delivery = try await service.resolve(item)
                            guard phase == .active, ledger.modelBinding == service.binding,
                                ledger.mailSync.pending.contains(item)
                            else { throw MailSyncError.stale }
                            return delivery.bill
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.reason.title).font(.headline)
                            if let details = item.details { Text(details).font(.caption).foregroundStyle(.secondary) }
                            let account = labels[item.accountID] ?? "账单邮箱"
                            let date = item.mailDate ?? Date(timeIntervalSince1970: TimeInterval(item.received))
                            let when = date.formatted(date: .abbreviated, time: .shortened)
                            Text(item.mailDate == nil ? "\(account) · 发现于 \(when)" : "\(account) · \(when)")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .disabled(item.reason == .tooLarge || item.reason == .changed || ledger.mailSync.running)
                        .accessibilityIdentifier("mail.pending.\(item.uid)")
                    Button {
                        removing = item
                    } label: {
                        Image(systemName: "minus.circle").frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("移除待办")
                }
            }
        } header: {
            HStack {
                Text("待处理邮件 · \(ledger.mailSync.pending.count) 封")
                if ledger.mailSync.running { ProgressView().controlSize(.small) }
            }
        } footer: {
            Text("点选后从原邮箱重新读取，核对时会再次查重。无法打开时可直接导入原附件。")
        }
        .task(id: ledger.mailSync.pending.map(\.accountID)) {
            guard let accounts = try? await ledger.mailboxService().accounts(), !Task.isCancelled else { return }
            labels = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.maskedLogin) })
        }
    }

    private func details(_ part: MailBill.Part, at index: Int, in preview: Preview) -> some View {
        Section {
            if let summary = part.summary {
                LabeledContent("本期应还", value: Yuan.format(summary.totalFen))
                if let least = summary.minimumFen { LabeledContent("最低还款", value: Yuan.format(least)) }
                if let day = summary.dueDay { LabeledContent("到期还款日", value: day) }
            }
            ForEach(part.documents.indices, id: \.self) { i in
                let document = part.documents[i]
                LabeledContent(document.source.name, value: "\(document.lines.count) 笔明细")
                    .font(.headline)
                ForEach(document.lines.prefix(3), id: \.row) { line in
                    LabeledContent(line.merchant, value: Yuan.format(line.amountFen)).font(.subheadline)
                }
                if document.lines.count > 3 {
                    Text("另有 \(document.lines.count - 3) 笔，可在对账时展开查看。").font(.footnote)
                }
                if !document.skipped.isEmpty {
                    Text("跳过 \(document.skipped.count) 行，请核对原件。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if part.isLocked {
                MailAttachmentPassword(format: part.lockedZIP == nil ? "PDF" : "ZIP") { password in
                    run(sample: preview.sample, item: preview.item) {
                        try await MailBillReader.unlock(preview.bill, at: index, password: password)
                    }
                }
                .id(part.origin)
            }
            if let notice = part.notice { Text(notice).font(.subheadline).foregroundStyle(.secondary) }
        } header: {
            Text(part.origin)
        } footer: {
            if part.summary != nil { Text("还款摘要只供核对，不会新增支出或变更负债。") }
        }
        .monospacedDigit()
    }

    private func choose() {
        #if DEBUG
            if ledger.isolatedFixture != nil, let encoded = ProcessInfo.processInfo.environment["FOLIO_TEST_STATEMENT"],
                let data = Data(base64Encoded: encoded)
            {
                run(sample: false) {
                    let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".eml")
                    try data.write(to: url, options: .withoutOverwriting)
                    defer { try? FileManager.default.removeItem(at: url) }
                    return try await MailBillReader.read(url)
                }
                return
            }
        #endif
        picker = true
    }

    private func read(_ url: URL, sample: Bool = false) {
        run(sample: sample) { try await MailBillReader.read(url) }
    }

    private func run(
        sample: Bool, item: MailQueueItem? = nil, operation: @escaping @MainActor () async throws -> MailBill
    ) {
        guard reading == nil else { return }
        issue = nil
        reading = Task {
            do {
                let bill = try await operation()
                guard !Task.isCancelled else { return }
                preview = Preview(bill: bill, sample: sample, item: item)
            } catch {
                guard !Task.isCancelled else { return }
                issue = (error as? LocalizedError)?.errorDescription ?? ImportError.access.errorDescription
            }
            reading = nil
        }
    }

    private func reset() {
        reading?.cancel()
        reading = nil
        preview = nil
        issue = nil
    }
}

private struct MailAttachmentPassword: View {
    @State private var password = ""
    let format: String
    let unlock: (String) -> Void

    var body: some View {
        SecureField(format == "ZIP" ? "ZIP 解压密码" : "PDF 打开密码", text: $password)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onDisappear { password = "" }
        Button("仅解锁这份 \(format)") {
            unlock(password)
            password = ""
        }.disabled(password.isEmpty)
    }
}
