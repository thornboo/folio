import SwiftUI

struct ShareInboxView: View {
    @Environment(LedgerSession.self) private var ledger
    let snapshot: LedgerSnapshot
    let batches: [SharedBatch]
    var cleanup = false
    @State private var selection: SharedBatch?
    @State private var removing: SharedBatch?
    @State private var expanded = false

    private var inbox: ShareInbox { ledger.inbox }

    var body: some View {
        Group {
            if !batches.isEmpty || inbox.issue != nil {
                FolioCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Label(
                                cleanup ? "重复副本 · \(batches.count) 组" : "截图和文件 · \(batches.count) 组",
                                systemImage: cleanup ? "checkmark.circle" : "tray.full.fill"
                            )
                            .font(.headline).foregroundStyle(FolioTheme.accent)
                            Spacer()
                            if inbox.scanning {
                                ProgressView().controlSize(.small)
                            } else {
                                Button {
                                    inbox.refresh()
                                } label: {
                                    Image(systemName: "arrow.clockwise").frame(width: 36, height: 32)
                                }.accessibilityLabel("刷新收件箱")
                            }
                        }
                        if !cleanup, let issue = inbox.issue {
                            Text(issue).font(.subheadline).foregroundStyle(FolioTheme.danger)
                        }
                        ForEach(batches.prefix(expanded ? batches.count : 4)) { batch in
                            FolioDivider(inset: 0)
                            row(batch)
                        }
                        if batches.count > 4 {
                            Button(expanded ? "收起" : "查看全部 \(batches.count) 组") { expanded.toggle() }
                                .font(.subheadline)
                        }
                        Text(
                            cleanup
                                ? "已识别的流水都已重复，不计入待处理。移除共享副本不影响账本和原件。"
                                : inbox.enabledRules > 0
                                    ? "已启用 \(inbox.enabledRules) 条自动入账规则。剩余内容请在这里核对。使用 AI 需另行确认。"
                                    : "共享副本仅保存在本机。核对后再入账，使用 AI 需另行确认。"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }.privacySensitive()
            }
        }
        .sheet(item: $selection) { batch in
            AmountVisibilityGate {
                if batch.archive {
                    ReconciliationView(initialBatch: batch)
                } else {
                    SharedReview(batch: batch, snapshot: snapshot)
                }
            }
        }
        .confirmationDialog(
            "移除这组共享副本？",
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible, presenting: removing
        ) { batch in
            Button("从收件箱移除", role: .destructive) {
                Task { await inbox.remove(batch.files) }
            }
            Button("取消", role: .cancel) {}
        } message: { batch in
            Text("移除「\(batch.title)」的本机共享副本。来源 App 的原件和已入账记录会保留。")
        }
    }

    private func row(_ batch: SharedBatch) -> some View {
        let summary = inbox.summaries[batch.id]
        let issue = inbox.errors[batch.id]
        let busy = !batch.archive && inbox.scanning && summary == nil && issue == nil
        return HStack(spacing: 6) {
            Button {
                selection = batch
            } label: {
                HStack(spacing: 12) {
                    FolioIconBadge(
                        symbol: batch.archive ? "doc.zipper" : batch.photos ? "photo.on.rectangle" : "doc.text",
                        color: FolioTheme.accent, size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text([summary?.source, batch.title].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline.weight(.semibold))
                        if let first = batch.files.first {
                            Text(first.received, format: .dateTime.month().day().hour().minute())
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if let issue {
                            Text(issue).font(.caption).foregroundStyle(FolioTheme.danger)
                        } else {
                            Text(batch.archive ? "点按在本机解压并核对" : summary?.detail ?? "本机识别中…")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityHint(batch.archive ? "在批量对账中打开" : "打开核对，设置本批授权")
            .accessibilityIdentifier(
                batch.archive ? "inbox.archive" : batch.photos ? "inbox.photos" : "inbox.statement")

            Button {
                removing = batch
            } label: {
                Image(systemName: summary?.duplicatesOnly == true ? "checkmark.circle" : "trash")
                    .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(summary?.duplicatesOnly == true ? "移除已重复的共享副本" : "移除共享副本")
            .accessibilityIdentifier("inbox.remove")
        }
    }
}

private struct SharedReview: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let batch: SharedBatch
    let snapshot: LedgerSnapshot
    @State private var pictures = [ReceiptImage]()
    @State private var preview: ImportPreview?
    @State private var grant: InboxStatementPlan?
    @State private var source: StatementSource?
    @State private var alias = ""
    @State private var posting = PostingOptions()
    @State private var request: UUID?
    @State private var issue: String?

    init(batch: SharedBatch, snapshot: LedgerSnapshot) {
        self.batch = batch
        self.snapshot = snapshot
        _request = State(initialValue: batch.photos ? UUID() : nil)
    }

    private var accounts: [ImportAccount] { ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts) }

    var body: some View {
        Group {
            if !pictures.isEmpty {
                ReceiptImportView(snapshot: snapshot, alias: "", shared: batch, images: pictures)
            } else if let preview {
                ImportPreviewView(initial: preview, snapshot: snapshot, shared: batch, authorization: grant)
            } else {
                NavigationStack {
                    List {
                        if batch.photos {
                            if issue == nil { ProgressView("正在本机处理图片") }
                        } else {
                            fileSettings
                            PostingPermission(options: $posting, accounts: accounts)
                        }
                        if let issue {
                            Text(issue).foregroundStyle(FolioTheme.danger)
                        }
                        if !batch.photos || issue != nil {
                            Button {
                                request = UUID()
                            } label: {
                                if request != nil {
                                    ProgressView().frame(maxWidth: .infinity)
                                } else {
                                    Text(batch.photos ? "重试" : posting.automatic ? "核对授权与交易" : "预览交易")
                                        .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 34)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(posting.automatic && posting.limits?.valid != true)
                            .accessibilityIdentifier("inbox.preview")
                            .listRowBackground(Color.clear)
                        }
                    }
                    .disabled(request != nil)
                    .scrollContentBackground(.hidden)
                    .folioCanvasBackground()
                    .scrollDismissesKeyboard(.interactively)
                    .navigationTitle(batch.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    }
                }
                .task(id: request) { [request] in
                    guard let token = request else { return }
                    await prepare(token)
                }
            }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: phase) {
            if phase == .background || (phase != .active && grant != nil) { dismiss() }
        }
    }

    private var fileSettings: some View {
        Section {
            if let summary = ledger.inbox.summaries[batch.id] {
                if let name = summary.source { LabeledContent("识别来源", value: name) }
                Text(summary.detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            Picker("账单来源", selection: $source) {
                Text("自动识别").tag(nil as StatementSource?)
                ForEach(StatementSource.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            TextField("账号别名（可选）", text: $alias)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        } footer: {
            Text("文件在本机解析。若区分同平台的不同账号，请使用与以往导入一致的别名。实际入账以接下来的预览为准。")
        }.listRowBackground(FolioTheme.card)
    }

    private func prepare(_ token: UUID) async {
        issue = nil
        defer { if request == token { request = nil } }
        do {
            if batch.photos {
                let prepared = try await ledger.inbox.pictures(batch)
                guard !Task.isCancelled, request == token else { return }
                pictures = prepared
            } else {
                let document = try await ledger.inbox.statement(batch, source: source, alias: alias)
                try Task.checkCancellation()
                if posting.automatic {
                    guard let limits = posting.limits, limits.valid else { throw ImportError.invalidChoice }
                    let plan = try await ledger.prepareInboxStatement(document, limits: limits)
                    guard !Task.isCancelled, request == token else { return }
                    grant = plan
                    preview = plan.preview
                } else {
                    let checked = try await ledger.previewImport(document, options: .init())
                    guard !Task.isCancelled, request == token else { return }
                    preview = checked
                }
            }
        } catch {
            if !Task.isCancelled, request == token { issue = ShareInbox.message(error) }
        }
    }
}
