import SwiftUI
import UniformTypeIdentifiers

struct ImportCenter: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    var startAtHistory = false
    @State private var source: StatementSource?
    @State private var alias = ""
    @State private var showPicker = false
    @State private var showReceipts = false
    @State private var showPostingRules = false
    @State private var showReconciliation = false
    @State private var showTrial = false
    @State private var showNotices = false
    @State private var showMail = false
    @State private var reading: Task<Void, Never>?
    @State private var preview: ImportPreview?
    @State private var review: ImportEvidence?
    @State private var filter = InboxAgenda.Filter.all
    @State private var showAll = false
    @State private var issue: String?

    private var inbox: ImportInbox { snapshot.imports }
    static let types: [UTType] = [
        .commaSeparatedText, .tabSeparatedText, UTType(filenameExtension: "xlsx"),
    ].compactMap { $0 }

    var body: some View {
        let agenda = session.agenda(for: snapshot)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                    if hidden {
                        if !inbox.pending.isEmpty { pendingCard(inbox.pending) }
                    } else {
                        taskCenter(agenda).id("inbox.tasks")
                        if session.acceptsShares {
                            BookkeepingOverview(snapshot: snapshot, home: false) { destination in
                                filter = .all
                                withAnimation(reduceMotion ? nil : .snappy) {
                                    switch destination {
                                    case .inbox: scroll.scrollTo("inbox.tasks", anchor: .top)
                                    case .history: scroll.scrollTo("posting.history", anchor: .top)
                                    }
                                }
                            }
                        }
                    }

                    if session.acceptsShares {
                        let status = hidden ? nil : session.reconciliationStatus(for: snapshot)
                        ReconciliationEntry(status: status) {
                            showReconciliation = true
                        }.disabled(hidden)
                        if !hidden, !showsNoticeTask,
                            session.paymentInbox.hasContent || !session.paymentInbox.sources.isEmpty
                        {
                            PaymentNoticeEntry(inbox: session.paymentInbox) { showNotices = true }
                        }
                    }

                    Button {
                        showReceipts = true
                    } label: {
                        FolioCard(padding: 0) {
                            FolioLedgerLine(symbol: "doc.viewfinder", tint: FolioTheme.accent, disclosure: !hidden) {
                                Text("图片记账").font(FolioFont.headline)
                                Text("支付或退款凭证 · 本机或 AI 识别")
                                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            } value: {
                                EmptyView()
                            }
                            .padding(.horizontal, FolioLayout.cardInset)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(hidden)
                    .accessibilityIdentifier("imports.receipts")

                    importCard

                    if !inbox.batches.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            FolioSectionHeader("导入记录", subtitle: "\(inbox.batches.count) 批").id("posting.history")
                            VStack(spacing: 10) {
                                ForEach(inbox.batches) { batch in
                                    ImportBatchCard(batch: batch, snapshot: snapshot, hidden: hidden) { issue = $0 }
                                }
                            }
                        }
                    }

                    helpCard
                }
                .frame(maxWidth: FolioLayout.maxContentWidth)
                .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .task {
                if startAtHistory && !hidden { scroll.scrollTo("posting.history", anchor: .top) }
            }
        }
        .folioCanvasBackground()
        .refreshable {
            session.inbox.refresh()
            session.refreshPaymentInbox()
        }
        .navigationTitle("账单导入")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if session.acceptsShares {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("自动入账") { showPostingRules = true }
                        .accessibilityValue("\(session.inbox.enabledRules) 条已启用")
                        .disabled(hidden || session.saving || reading != nil)
                        .accessibilityIdentifier("imports.posting")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                CreditVisibilityButton(hidden: $hidden).disabled(reading != nil || session.saving)
            }
        }
        .sheet(isPresented: $showPostingRules) {
            AmountVisibilityGate {
                NavigationStack {
                    PostingRulesView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showPostingRules = false }.accessibilityIdentifier("posting.done")
                            }
                        }
                }
            }
        }
        .disabled(reading != nil || session.saving)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: Self.types) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { issue = ImportError.access.errorDescription }
            }
        }
        .sheet(item: $preview) { initial in
            AmountVisibilityGate { ImportPreviewView(initial: initial, snapshot: snapshot) }
        }
        .sheet(isPresented: $showReceipts) {
            AmountVisibilityGate { ReceiptImportView(snapshot: snapshot, alias: alias) }
        }
        .sheet(isPresented: $showReconciliation) {
            AmountVisibilityGate { ReconciliationView() }
        }
        .sheet(isPresented: $showTrial) {
            AmountVisibilityGate { ReconciliationView(mode: .trial) }
        }
        .sheet(isPresented: $showNotices) {
            AmountVisibilityGate {
                NavigationStack { PaymentNoticeInboxView() }
            }
        }
        .sheet(isPresented: $showMail) {
            AmountVisibilityGate { ReconciliationView(openMail: true) }
        }
        .sheet(item: $review) { event in
            AmountVisibilityGate { ImportReviewView(event: event, snapshot: snapshot) }
        }
        .alert("未能处理账单", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
        .onDisappear { reading?.cancel() }
        .onChange(of: agenda.filters) {
            if !agenda.filters.contains(filter) { filter = .all }
        }
        .onChange(of: hidden) {
            if hidden {
                filter = .all
                showAll = false
            }
        }
    }

    private var showsNoticeTask: Bool {
        let notices = session.paymentInbox
        return notices.pending > 0 || notices.requiresAttention || notices.matching
    }

    @ViewBuilder private func taskCenter(_ agenda: InboxAgenda) -> some View {
        if agenda.hasAttention || agenda.matching || !agenda.cleanup.isEmpty {
            let selected = agenda.filters.contains(filter) ? filter : .all
            let all = selected == .all
            let incoming = all || selected == .incoming
            let records =
                all
                ? agenda.conflicts + agenda.records
                : selected == .conflicts ? agenda.conflicts : selected == .records ? agenda.records : []
            let count = agenda.count(for: selected)
            let cleanupOnly = selected == .cleanup || (all && !agenda.hasAttention && !agenda.matching)
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                FolioSectionHeader(
                    "收件箱", subtitle: cleanupOnly ? "\(agenda.cleanup.count) 组可清理" : (count > 0 ? "\(count) 项待处理" : nil)
                ) {
                    if agenda.filters.count > 2 || (agenda.hasAttention && !agenda.cleanup.isEmpty) {
                        filters(agenda, selected: selected)
                    }
                }
                if !records.isEmpty { pendingCard(records) }
                if incoming, showsNoticeTask {
                    PaymentNoticeEntry(inbox: session.paymentInbox) { showNotices = true }
                }
                if incoming, agenda.mail > 0 || session.mailSync.warning != nil {
                    mailEntry(agenda.mail)
                }
                if incoming, !agenda.shared.isEmpty || session.inbox.issue != nil {
                    ShareInboxView(snapshot: snapshot, batches: agenda.shared)
                }
                if all || selected == .cleanup, !agenda.cleanup.isEmpty {
                    ShareInboxView(snapshot: snapshot, batches: agenda.cleanup, cleanup: true)
                }
            }
            .privacySensitive()
        } else if session.acceptsShares {
            Label("收件箱暂无待处理账单", systemImage: "tray")
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
                .padding(.horizontal, 4)
        }
    }

    private func filters(_ agenda: InboxAgenda, selected: InboxAgenda.Filter) -> some View {
        Menu {
            ForEach(agenda.filters, id: \.self) { option in
                Button {
                    filter = option
                    showAll = false
                } label: {
                    let title = option == .all ? option.rawValue : option.rawValue + " · \(agenda.count(for: option))"
                    if option == selected {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
                .accessibilityIdentifier("tasks.filter.\(option.rawValue)")
            }
        } label: {
            Label(selected.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                .font(FolioFont.detail.weight(.medium))
                .foregroundStyle(FolioTheme.accent)
                .frame(minHeight: FolioLayout.minHit)
        }
        .accessibilityLabel("筛选收件箱，\(selected.rawValue)")
        .accessibilityIdentifier("tasks.filter")
    }

    private func mailEntry(_ count: Int) -> some View {
        let first = session.mailSync.pending.first
        return Button {
            showMail = true
        } label: {
            FolioCard(padding: 0) {
                FolioLedgerLine(symbol: "envelope", tint: FolioTheme.accent, disclosure: true) {
                    Text(count > 0 ? "\(count) 封账单邮件待处理" : "检查邮箱同步").font(FolioFont.headline)
                    Text(session.mailSync.warning ?? first?.reason.title ?? "查看摘要和附件")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } value: {
                    if let first, session.mailSync.warning == nil {
                        Text(count == 1 ? "发现于" : "最近发现")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        Text(Date(timeIntervalSince1970: TimeInterval(first.received)), format: .dateTime.month().day().hour().minute())
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
                .padding(.horizontal, FolioLayout.cardInset)
            }
        }
        .buttonStyle(.plain)
        .privacySensitive()
        .accessibilityIdentifier("imports.mailQueue")
    }

    private func pendingCard(_ events: [ImportEvidence]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if hidden { FolioSectionHeader("待确认流水", subtitle: "显示金额后可核对") }
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    let items = events.prefix(showAll ? events.count : 3)
                    let sources = hidden ? [:] : pendingSources(for: items)
                    ForEach(items) { event in
                        if event.id != items.first?.id { FolioDivider() }
                        pendingRow(event, source: sources[event.batchID] ?? event.source.name)
                    }
                    if events.count > 3 {
                        FolioDivider(inset: 0)
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showAll.toggle() }
                        } label: {
                            Text(showAll ? "收起" : "查看全部 \(events.count) 笔流水")
                                .font(FolioFont.detail.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(FolioTheme.accent)
                    }
                }
                .padding(.horizontal, FolioLayout.cardInset)
                .padding(.vertical, 4)
            }
        }
        .privacySensitive()
    }

    private func pendingSources(for items: ArraySlice<ImportEvidence>) -> [String: String] {
        var remaining = Set(items.map(\.batchID))
        var labels = [String: String]()
        for batch in inbox.batches where remaining.remove(batch.id) != nil {
            let origin = batch.fromNotices ? "通知" : batch.fromMailbox ? "邮件" : batch.fromImages ? "图片" : "文件"
            labels[batch.id] = "\(batch.source.name) · \(origin)"
            if remaining.isEmpty { break }
        }
        return labels
    }

    private func pendingRow(_ event: ImportEvidence, source: String) -> some View {
        let compare = !hidden && event.requiresComparison
        let symbol = hidden ? "eye.slash" : compare ? "square.on.square" : event.line.symbol
        let reason = event.reason?.title ?? "核对账单"
        return Button {
            review = event
        } label: {
            FolioLedgerLine(
                symbol: symbol, tint: compare ? FolioTheme.warning : FolioTheme.accent, disclosure: !hidden
            ) {
                Text(hidden ? "待核对流水" : event.line.merchant)
                    .font(FolioFont.headline).foregroundStyle(FolioTheme.text)
                if !hidden {
                    Text(source).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    Text(compare ? "比对 · \(reason)" : reason)
                        .font(FolioFont.caption)
                        .foregroundStyle(compare ? FolioTheme.warning : FolioTheme.secondaryText)
                }
            } value: {
                FolioLedgerAmount(hidden ? "••••" : Yuan.format(event.line.amountFen))
                    .font(FolioFont.amount).foregroundStyle(FolioTheme.text)
                    .accessibilityLabel(hidden ? "金额已隐藏" : Yuan.format(event.line.amountFen))
                if !hidden {
                    Text(event.line.compactTime)
                        .font(FolioFont.caption).monospacedDigit().foregroundStyle(FolioTheme.secondaryText)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(hidden ? "显示金额后查看" : compare ? "比对已有流水" : "核对这笔流水")
        .accessibilityIdentifier(hidden ? "imports.review.hidden" : "imports.review.\(event.line.merchant)")
        .disabled(hidden)
    }

    private var importCard: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 12) {
                FolioSectionHeader("从文件导入") {
                    Label("仅本机解析", systemImage: "lock.fill")
                        .font(FolioFont.caption.weight(.semibold))
                        .foregroundStyle(FolioTheme.positive)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(FolioTheme.positive.opacity(0.12), in: Capsule())
                }

                HStack {
                    Text("账单来源").font(FolioFont.detail)
                    Spacer()
                    Picker("账单来源", selection: $source) {
                        Text("自动识别").tag(nil as StatementSource?)
                        ForEach(StatementSource.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("imports.source")
                }

                FolioDivider(inset: 0)

                DisclosureGroup(cleaned(alias).map { "账号别名 · \($0)" } ?? "同一平台有多个账号？（可选）") {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("例如：个人、家庭", text: $alias)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(
                                FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous)
                            )
                            .accessibilityIdentifier("imports.alias")
                        Text("通常留空。同一平台区分不同账号时使用固定别名即可。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline)

                Text(hidden ? "显示金额后可导入和核对账单。" : "支持 CSV、TSV 和 XLSX 文件。")
                    .font(FolioFont.caption)
                    .foregroundStyle(FolioTheme.secondaryText)
                NavigationLink(value: LedgerDestination.ledgerMigration) {
                    Label("从 iCost 或鲨鱼记账迁移", systemImage: "square.and.arrow.down")
                }
                .disabled(hidden)
                .accessibilityIdentifier("imports.ledgerMigration")
                if session.acceptsShares {
                    Button("只读试导入", systemImage: "doc.text.magnifyingglass") { showTrial = true }
                        .disabled(hidden || reading != nil)
                        .accessibilityIdentifier("imports.trial")
                }
                Button(action: choose) {
                    HStack(spacing: 8) {
                        if reading != nil {
                            ProgressView().tint(FolioTheme.onAction)
                        } else {
                            Image(systemName: "folder.fill")
                        }
                        Text(reading == nil ? "选择账单文件" : "正在读取账单")
                    }
                }
                .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                .accessibilityIdentifier("imports.choose")
                .disabled(hidden)
            }
        }
    }

    private var helpCard: some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("导入帮助").font(.subheadline.weight(.bold))
                DisclosureGroup("如何分享到收件箱？") {
                    Text(
                        "在照片或文件里选中凭证，点分享，选择 folio 并保存。打开 folio 后，符合已启用规则的支出会自动入账，其余内容在这里核对。一次最多 24 项，截图每 8 张一组。找不到 folio 时，点分享列表的「更多」。"
                    )
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
                .font(.subheadline)
                FolioDivider(inset: 0)
                DisclosureGroup("支持哪些账单文件？") {
                    Text("支付宝、微信支付、云闪付和银行导出的 CSV、TSV 或 XLSX 都可以导入。ZIP 或多份文件请选「批量对账」。压缩包在本机解锁，核对后再入账。")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
                .font(.subheadline)
                FolioDivider(inset: 0)
                DisclosureGroup("会重复扣款或漏算吗？") {
                    Text("手动导入前可以预览。相同订单自动去重，跨平台流水（如支付宝和银行卡）可关联为一笔消费。")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
                .font(.subheadline)
            }
        }
    }

    private func choose() {
        #if DEBUG
            let env = ProcessInfo.processInfo.environment
            if env["FOLIO_TEST_LEDGER"].flatMap(UUID.init(uuidString:)) != nil,
                let fixture = env["FOLIO_TEST_STATEMENT"], let data = Data(base64Encoded: fixture)
            {
                let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).csv")
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    read(url, testCopy: true)
                } catch { issue = ImportError.access.errorDescription }
                return
            }
        #endif
        showPicker = true
    }

    private func read(_ url: URL, testCopy: Bool = false) {
        let selected = source
        let scope = alias
        reading = Task {
            defer {
                #if DEBUG
                    if testCopy { try? FileManager.default.removeItem(at: url) }
                #endif
                reading = nil
            }
            do {
                let statement = try await StatementReader.read(url, preferredSource: selected, alias: scope)
                let proposal = try await session.previewImport(statement, options: .init())
                guard !Task.isCancelled else { return }
                preview = proposal
            } catch {
                if !Task.isCancelled { issue = FolioIssue.file.message(error) }
            }
        }
    }
}

private struct ImportBatchCard: View {
    private struct ClassificationReview: Identifiable {
        let id = UUID()
        let requests: Set<String>
    }

    @Environment(LedgerSession.self) private var session
    let batch: ImportBatch
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let onFailure: (String) -> Void
    @State private var expanded = false
    @State private var showAll = false
    @State private var showAllExpenses = false
    @State private var retained: Set<String>?
    @State private var review: ClassificationReview?
    @State private var confirming = false
    @State private var request = UUID()

    private var reviewRevision: UUID? {
        expanded && !hidden && !batch.undone ? snapshot.revision : nil
    }

    var body: some View {
        FolioCard(padding: 15, cornerRadius: 20) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    FolioDivider(inset: 0).padding(.vertical, 4)
                    if batch.undone {
                        Text(batch.retained > 0 ? "已撤销导入，保留了 \(batch.retained) 笔有其他来源或后续改动的账单。" : "这批导入已撤销。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        LabeledContent("已入账", value: "\(batch.added) 笔").font(.caption)
                        LabeledContent("关联已有", value: "\(batch.matched) 笔").font(.caption)
                        LabeledContent("待确认", value: "\(batch.pending) 笔").font(.caption)
                        LabeledContent("已忽略", value: "\(batch.ignored) 笔").font(.caption)
                        LabeledContent("重复 / 跳过", value: "\(batch.duplicate) / \(batch.skipped) 笔").font(.caption)
                        if !hidden, let expenses = batch.standing, !expenses.isEmpty {
                            FolioDivider(inset: 0)
                            Text("自动入账 \(expenses.count) 笔").font(.subheadline.weight(.semibold))
                            Text("商户、扣款账户和金额均符合当时的授权。").font(.caption).foregroundStyle(.secondary)
                            ForEach(expenses.prefix(showAllExpenses ? expenses.count : 5)) { expense in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(expense.merchant).lineLimit(1)
                                        Text(expense.account).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Yuan.format(expense.amountFen)).monospacedDigit()
                                }
                                .font(.subheadline).privacySensitive()
                            }
                            if expenses.count > 5 {
                                Button(showAllExpenses ? "收起自动入账明细" : "查看全部 \(expenses.count) 笔自动入账") {
                                    showAllExpenses.toggle()
                                }.font(.subheadline)
                            }
                        }
                        if !hidden, let retained, !retained.isEmpty {
                            retentionDetails(retained)
                        }
                        Button("撤销这批导入", role: .destructive) { confirming = true }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.danger)
                            .padding(.top, 4)
                            .accessibilityIdentifier("imports.undo")
                            .disabled(hidden || retained == nil)
                            .confirmationDialog(
                                "撤销这批导入？", isPresented: $confirming, titleVisibility: .visible, presenting: retained
                            ) { ids in
                                Button("确认撤销", role: .destructive) {
                                    Task {
                                        do {
                                            try await session.save {
                                                try await $0.undoImport(
                                                    batch.id, requestID: request, expectedRetained: ids)
                                            }
                                        } catch { onFailure(messageForLedgerError(error)) }
                                    }
                                }
                                Button("取消", role: .cancel) {}
                            } message: { ids in
                                let action =
                                    ids.isEmpty
                                    ? "将冲销本批独立新增的账单，已有账单只解除本批来源。"
                                    : "将保留清单中的 \(ids.count) 笔，冲销其余独立新增的账单，并解除本批来源。"
                                Text(
                                    (batch.fromImages || batch.standing != nil || batch.reconciliationID != nil)
                                        ? action + "被冲销账单的同批自动分类也会撤销，已用额度不退回。"
                                        : action)
                            }
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(batch.source.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if batch.fromNotices {
                            Text(batch.standing == nil ? "支付通知 · 手动确认" : "支付通知 · 自动入账")
                                .font(.caption2).foregroundStyle(FolioTheme.accent)
                        } else if batch.fromMailbox {
                            Text("邮箱附件 · 持续授权").font(.caption2).foregroundStyle(FolioTheme.accent)
                        } else if batch.reconciliationID != nil {
                            Text("批量对账").font(.caption2).foregroundStyle(FolioTheme.accent)
                        } else if batch.standing != nil {
                            Text(batch.fromImages ? "凭证图片 · 持续授权" : "账单文件 · 持续授权")
                                .font(.caption2).foregroundStyle(FolioTheme.accent)
                        } else if batch.fromImages {
                            Text(batch.authorizedImages ? "凭证图片 · 本批授权" : "凭证图片 · 手动确认")
                                .font(.caption2).foregroundStyle(FolioTheme.accent)
                        }
                        Text(batch.createdAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(batch.undone ? "已撤销" : "入账 \(batch.added) · 待确认 \(batch.pending)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("imports.batch.\(batch.source.rawValue)")
            }
        }
        .task(id: reviewRevision) {
            confirming = false
            retained = nil
            showAll = false
            showAllExpenses = false
            guard let reviewRevision else { return }
            do {
                let ids = try await session.retainedImportEntries(batch.id, revision: reviewRevision)
                guard !Task.isCancelled else { return }
                retained = ids
            } catch {
                guard !Task.isCancelled else { return }
                onFailure(messageForLedgerError(error))
            }
        }
        .sheet(item: $review) { scope in
            AmountVisibilityGate {
                AgentActionSheet(
                    personal: session, preferences: session.preferences, importClassifications: scope.requests)
            }
        }
    }

    private func retentionDetails(_ ids: Set<String>) -> some View {
        let entries = snapshot.entries.filter { ids.contains($0.id) }
        let requests = entries.compactMap { entry -> String? in
            guard let detail = entry.classification, detail.agentAssigned else { return nil }
            return detail.operationID
        }
        return VStack(alignment: .leading, spacing: 8) {
            FolioDivider(inset: 0)
            Text("撤销后仍会保留 \(ids.count) 笔")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("imports.retained")
            ForEach(entries.prefix(showAll ? entries.count : 3)) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    LabeledContent(entry.title, value: Yuan.format(entry.amountFen))
                    Text("\(entry.businessDay) · \(entry.accountName)").foregroundStyle(.secondary)
                }
            }
            if entries.count > 3 {
                Button(showAll ? "收起" : "查看全部 \(entries.count) 笔") { showAll.toggle() }
            }
            Text("有其他来源、已核销、已出账或有后续改动的账单会保留。")
                .foregroundStyle(.secondary)
            if !requests.isEmpty {
                Button("先撤销分类") { review = ClassificationReview(requests: Set(requests)) }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("imports.undoClassifications")
            }
        }
        .font(.caption)
    }
}
