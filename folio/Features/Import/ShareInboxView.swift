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
                FolioCard(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text(cleanup ? "重复副本" : "截图和文件")
                                .font(FolioFont.headline)
                            Text("\(batches.count) 组")
                                .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                            Spacer(minLength: 0)
                            if inbox.scanning {
                                ProgressView().controlSize(.small)
                                    .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                                    .accessibilityLabel("正在刷新收件箱")
                            } else {
                                Button {
                                    inbox.refresh()
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                        .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("刷新收件箱")
                            }
                        }
                        if !cleanup, let issue = inbox.issue {
                            Text(issue).font(FolioFont.detail).foregroundStyle(FolioTheme.danger)
                                .padding(.bottom, 8)
                        }
                        ForEach(batches.prefix(expanded ? batches.count : 4)) { batch in
                            FolioDivider(inset: batch.id == batches.first?.id ? 0 : 50)
                            row(batch)
                        }
                        if batches.count > 4 {
                            FolioDivider(inset: 0)
                            Button {
                                expanded.toggle()
                            } label: {
                                Text(expanded ? "收起" : "查看全部 \(batches.count) 组")
                                    .font(FolioFont.detail.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                                    .contentShape(Rectangle())
                            }
                        }
                        Text(
                            cleanup
                                ? "重复副本不计入待处理。移除副本不会删除原件或已入账的记录。"
                                : inbox.enabledRules > 0
                                    ? "已启用 \(inbox.enabledRules) 条自动入账规则。其余账单请逐组核对，使用 AI 需另行确认。"
                                    : "共享副本只保存在本机。核对后再入账，使用 AI 需另行确认。"
                        )
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                    .padding(.top, 4)
                    .padding(.bottom, FolioLayout.cardInset)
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
        let symbol = batch.archive ? "doc.zipper" : batch.photos ? "photo.on.rectangle" : "doc.text"
        return HStack(spacing: 4) {
            Button {
                selection = batch
            } label: {
                FolioLedgerLine(symbol: symbol, tint: FolioTheme.accent, disclosure: !busy) {
                    Text([summary?.source, batch.title].compactMap { $0 }.joined(separator: " · "))
                        .font(FolioFont.headline)
                    if let first = batch.files.first {
                        let when = first.received.formatted(.dateTime.month().day().hour().minute())
                        Text("\(when) 收到")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                    if let issue {
                        Text(issue).font(FolioFont.caption).foregroundStyle(FolioTheme.danger)
                    } else if let summary, !summary.detail.isEmpty {
                        Text(summary.detail)
                            .font(FolioFont.caption).monospacedDigit().foregroundStyle(FolioTheme.secondaryText)
                    }
                    Text(busy ? "正在本机识别…" : batch.archive ? "在本机解压并核对" : cleanup ? "查看重复副本" : "打开核对")
                        .font(FolioFont.caption.weight(.medium))
                        .foregroundStyle(busy ? FolioTheme.secondaryText : FolioTheme.accent)
                } value: {
                    EmptyView()
                }
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityHint(batch.archive ? "在批量对账中打开" : "打开核对，设置本批授权")
            .accessibilityIdentifier(
                batch.archive ? "inbox.archive" : batch.photos ? "inbox.photos" : "inbox.statement")

            Button {
                removing = batch
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(FolioTheme.secondaryText)
                    .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
                    .contentShape(Rectangle())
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
