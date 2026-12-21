import SwiftUI
import UniformTypeIdentifiers

struct MailBillView: View {
    private struct Preview {
        let bill: MailBill
        let sample: Bool
    }

    @Environment(\.scenePhase) private var phase
    @Environment(LedgerSession.self) private var ledger
    @State private var preview: Preview?
    @State private var picker = false
    @State private var mailbox = false
    @State private var reading: Task<Void, Never>?
    @State private var issue: String?
    let review: ([StatementDocument]) -> Void

    var body: some View {
        List {
            if let preview {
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
                            review(preview.bill.documents)
                        }
                        .font(.headline).accessibilityIdentifier("mail.review")
                    } footer: {
                        Text("请先核实邮件来源。下一步会匹配账户、查重并显示待确认项，你确认后才会写入账本。")
                    }
                }
            } else if reading == nil {
                Section {
                    Button {
                        mailbox = true
                    } label: {
                        Label("从邮箱查找", systemImage: "tray.full")
                    }.accessibilityIdentifier("mail.mailbox")
                } footer: {
                    Text("连接 QQ 邮箱、163 邮箱或自定义 IMAP，也可先试用模拟邮箱。")
                }
                Section {
                    Button(action: choose) {
                        Label("选择邮件文件", systemImage: "envelope.open")
                    }.accessibilityIdentifier("mail.choose")
                    Button {
                        guard let url = Bundle.main.url(forResource: "05-bill", withExtension: "eml") else {
                            issue = "没有找到示例邮件。"
                            return
                        }
                        read(url, sample: true)
                    } label: {
                        Label("试用虚构邮件", systemImage: "doc.text.magnifyingglass")
                    }.accessibilityIdentifier("mail.sample")
                } footer: {
                    Text("一次选择一封 .eml 邮件，最多 24 MB。可识别正文表格、还款摘要，以及 CSV、TSV、XLSX、文字 PDF 和普通 ZIP 附件。")
                }
                Section {
                    Label("只在本机解析", systemImage: "lock.shield")
                    Text("本地文件无需登录邮箱。folio 不会打开邮件里的链接、加载远程图片或把邮件发给 AI。退出预览后不保留邮件原文。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if reading != nil { ProgressView("正在本机解析") }
            if let issue { Text(issue).foregroundStyle(FolioTheme.danger) }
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
            if part.lockedPDF != nil {
                MailPDFPassword { password in
                    run(sample: preview.sample) {
                        try await MailBillReader.unlock(preview.bill, at: index, password: password)
                    }
                }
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

    private func run(sample: Bool, operation: @escaping @MainActor () async throws -> MailBill) {
        guard reading == nil else { return }
        issue = nil
        reading = Task {
            do {
                let bill = try await operation()
                guard !Task.isCancelled else { return }
                preview = Preview(bill: bill, sample: sample)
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

private struct MailPDFPassword: View {
    @State private var password = ""
    let unlock: (String) -> Void

    var body: some View {
        SecureField("PDF 打开密码", text: $password)
        Button("仅解锁这份 PDF") {
            unlock(password)
            password = ""
        }.disabled(password.isEmpty)
    }
}
