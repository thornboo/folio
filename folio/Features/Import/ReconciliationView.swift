import SwiftUI
import UniformTypeIdentifiers

struct ReconciliationView: View {
    private struct Selection {
        let id = UUID()
        let documents: [StatementDocument]
        let files: [ShareFile]
        var fromMail = false
        var mailItem: MailQueueItem?
    }

    private struct Request: Equatable {
        let selection: UUID
        let choices: ReconciliationChoices
        let revision: UUID
        let retry: Int
    }

    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var choices = ReconciliationChoices()
    @State private var selection: Selection?
    @State private var pending: StatementBatchReader?
    @State private var plan: ReconciliationPlan?
    @State private var finished: ReconciliationPlan?
    @State private var reviewedDue: ReconciliationDue?
    @State private var selectedShares = Set<String>()
    @State private var picker = false
    @State private var mail = false
    @State private var settings = false
    @State private var completion = false
    @State private var confirming = false
    @State private var saving = false
    @State private var reading: Task<Void, Never>?
    @State private var issue: String?
    @State private var retry = 0
    @State private var initialized = false
    private let initialBatch: SharedBatch?
    private let mode: StatementMode

    init(openMail: Bool = false, initialBatch: SharedBatch? = nil, mode: StatementMode = .standard) {
        self.mode = mode
        _mail = State(initialValue: mode == .standard && openMail)
        self.initialBatch = mode == .standard ? initialBatch : nil
    }

    private var snapshot: LedgerSnapshot? {
        if case .ready(let value) = ledger.state { return value }
        return nil
    }
    private var due: ReconciliationDue? {
        guard mode == .standard, let snapshot else { return nil }
        return ledger.reconciliation.due(on: BusinessDay.local(.now), inbox: snapshot.imports)
    }
    private var request: Request? {
        guard let selection, let snapshot, finished == nil, phase == .active, !saving else { return nil }
        return Request(selection: selection.id, choices: choices, revision: snapshot.revision, retry: retry)
    }
    private var ready: Bool {
        guard let plan, let request else { return false }
        return plan.input.choices == request.choices && plan.input.scope.revision == request.revision
    }
    private var accounts: [ImportAccount] {
        guard let snapshot else { return [] }
        return ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
    }

    private var title: String {
        if pending != nil { return "解锁账单" }
        if mode == .trial { return "只读试导入" }
        return finished == nil ? "批量对账" : "对账结果"
    }

    var body: some View {
        NavigationStack {
            List {
                if mode == .trial {
                    Section {
                        Text("所选文件只在本机核对，不会入账或更新对账进度。正式导入时请退出试读，重新选择文件。")
                        if ready, issue == nil, let plan { TrialSummary(plan) }
                    }
                }
                if let finished {
                    report(finished)
                } else if let pending, let number = pending.lockedNumber {
                    ArchivePasswordForm(
                        number: number, count: pending.count, bytes: pending.lockedSize ?? 0,
                        busy: reading != nil, issue: issue,
                        unlock: { unlock(pending, password: $0) }, cancel: clearSelection
                    ).id(number)
                } else {
                    if selection?.fromMail == true {
                        Section {
                            Label("邮件明细 · 等待确认", systemImage: "envelope")
                        } footer: {
                            Text("已排除还款摘要。请核对来源、金额和账户。本次需确认后导入，不会自动完成本期对账。")
                        }
                    } else {
                        periodPicker
                    }
                    if selection == nil {
                        fileChoices
                        if mode == .standard { schedule }
                    } else if let plan {
                        ReconciliationResults(plan: plan, accounts: accounts, held: $choices.held)
                        CoverageSection(
                            items: coverage(plan, for: due), target: plan.input.choices.period ?? due?.period)
                        ReconciliationAccounts(plan: plan, accounts: accounts, choices: $choices)
                        Button("重新选择账单") { clearSelection() }
                    } else if issue == nil {
                        ProgressView("正在核对账本和各平台流水")
                    }
                }
                if let issue, pending == nil {
                    Section {
                        Text(issue).foregroundStyle(FolioTheme.danger)
                        if selection != nil && finished == nil {
                            Button("重新核对") { retry += 1 }
                            if plan == nil { Button("重新选择账单") { clearSelection() } }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $mail) {
                MailBillView { documents, item in
                    choices = ReconciliationChoices()
                    issue = nil
                    selection = Selection(documents: documents, files: [], fromMail: true, mailItem: item)
                    mail = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finished == nil ? "取消" : "完成") { dismiss() }
                        .accessibilityIdentifier("reconciliation.done")
                }
                if mode == .standard && selection == nil && pending == nil && reading == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("定期对账") { settings = true }.accessibilityIdentifier("reconciliation.settings")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if mode == .standard, let plan, finished == nil {
                    Button {
                        if plan.importCount > 0 { confirming = true } else { save(plan) }
                    } label: {
                        Text(!ready ? "正在核对…" : plan.importCount == 0 ? "完成核对" : "核对并导入")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .disabled(!ready || issue != nil || (plan.importCount == 0 && plan.duplicates == 0))
                    .padding(.horizontal, 18).padding(.vertical, 8).background(.bar)
                    .accessibilityIdentifier("reconciliation.review")
                }
            }
            .disabled(saving)
            .overlay { if saving { ProgressView("正在保存").padding().background(.regularMaterial, in: Capsule()) } }
            .alert("确认本次对账？", isPresented: $confirming, presenting: plan) { current in
                Button("确认导入") { save(current) }.accessibilityIdentifier("reconciliation.commit")
                Button("返回核对", role: .cancel) {}
            } message: { current in
                Text("补录 \(current.newCount) 笔，关联 \(current.matches) 笔，另有 \(current.pending) 笔留待确认。重复项不入账。导入后可按来源撤销。")
            }
            .fileImporter(
                isPresented: $picker, allowedContentTypes: ImportCenter.types + [.zip], allowsMultipleSelection: true
            ) {
                result in
                switch result {
                case .success(let urls): read(urls)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        issue = ImportError.access.localizedDescription
                    }
                }
            }
            .sheet(isPresented: $settings, onDismiss: { choices.period = due?.period }) {
                AmountVisibilityGate { ReconciliationSettings(schedule: ledger.reconciliation) }
            }
            .sheet(isPresented: $completion) {
                if let due {
                    AmountVisibilityGate {
                        ReconciliationSettings(schedule: ledger.reconciliation, completion: due, checked: covered(due))
                    }
                }
            }
            .task(id: request) { await preview() }
            .onAppear {
                if !initialized {
                    choices.period = due?.period
                    selectedShares = Set(incoming.prefix(ShareWriter.maximumCount).map(\.id))
                    initialized = true
                    if let initialBatch { read([], shared: [initialBatch]) }
                }
            }
            .onDisappear {
                reading?.cancel()
                pending = nil
            }
            .onChange(of: phase) {
                if phase == .background && !saving {
                    reading?.cancel()
                    if !picker { clearSelection() }
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(saving)
    }

    private var periodPicker: some View {
        let today = BusinessDay.local(.now)
        let week = ReconciliationCadence.weekly.lastClosed(on: today)
        let month = ReconciliationCadence.monthly.lastClosed(on: today)
        return Section {
            Picker("对账范围", selection: $choices.period) {
                Text("全部流水").tag(nil as ReconciliationPeriod?)
                Text("上周").tag(week)
                Text("上月").tag(month)
                if let period = due?.period, period != week && period != month {
                    Text("最早待核对").tag(Optional(period))
                }
            }
            .accessibilityIdentifier("reconciliation.period")
            if let period = choices.period {
                Text(period.label).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var incoming: [SharedBatch] {
        mode == .standard ? ledger.inbox.batches.filter { !$0.photos } : []
    }

    @ViewBuilder private var fileChoices: some View {
        Section {
            if reading != nil {
                ProgressView("正在本机读取文件")
            } else {
                Button(action: choose) {
                    Label("选择账单文件（可多选）", systemImage: "folder.badge.plus")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 38)
                }.accessibilityIdentifier("reconciliation.choose")
            }
        } header: {
            Text("支付宝 · 微信支付 · 云闪付 · 银行卡")
        } footer: {
            Text("可混选 ZIP、CSV、TSV 和 XLSX。加密 ZIP 在本机逐个解锁。解压前后各限 24 份、合计 96 MB，单份 16 MB，最多 10,000 行。已设别名的账号请单独导入。")
        }
        if mode == .trial && reading == nil {
            Section {
                NavigationLink {
                    LegacyMigrationView(mode: .trial)
                } label: {
                    Label("试读 iCost 或鲨鱼记账", systemImage: "book.closed")
                }.accessibilityIdentifier("trial.legacy")
            }
        } else if reading == nil {
            Section {
                Button {
                    mail = true
                } label: {
                    Label("邮件账单", systemImage: "envelope")
                }.accessibilityIdentifier("reconciliation.mail")
            } footer: {
                Text("用银行月结单或申请导出的邮件补漏。可选择 .eml 文件或设置邮箱同步。")
            }
        }
        if !incoming.isEmpty && reading == nil {
            Section {
                DisclosureGroup("从收件箱选取 · \(selectedShares.count) 份") {
                    ForEach(incoming) { batch in
                        let source = ledger.inbox.summaries[batch.id]?.source
                        Toggle(
                            isOn: Binding(
                                get: { selectedShares.contains(batch.id) },
                                set: { value in
                                    if value {
                                        selectedShares.insert(batch.id)
                                    } else {
                                        selectedShares.remove(batch.id)
                                    }
                                })
                        ) {
                            Text([source, batch.title].compactMap { $0 }.joined(separator: " · "))
                            if let date = batch.files.first?.received {
                                Text(date.formatted(date: .numeric, time: .standard)).font(.caption)
                            }
                        }
                    }
                }
                Button("核对所选收件箱文件") { read([], shared: incoming.filter { selectedShares.contains($0.id) }) }
                    .disabled(selectedShares.isEmpty || ledger.inbox.scanning)
                    .accessibilityIdentifier("reconciliation.inbox")
            } footer: {
                Text("核对完成后只移除已完整处理的共享副本。有范围外或未读出流水的文件仍会保留。")
            }
        }
    }

    @ViewBuilder private var schedule: some View {
        if let due {
            Section("待对账") {
                Text(due.period.label).font(.headline)
                Text(due.names).foregroundStyle(.secondary)
                Button("已自行核对或本期无流水") { completion = true }
            }
            CoverageSection(items: coverage(nil, for: due).filter(\.hasFiles), target: due.period)
        } else {
            Section {
                Button {
                    settings = true
                } label: {
                    LabeledContent("应用内提醒", value: ledger.reconciliation.cadence.title)
                }
            } header: {
                Text("定期对账")
            } footer: {
                Text(
                    ledger.reconciliation.cadence == .off
                        ? "按周或按月提醒，方便定期补齐漏记的账单。" : "已核对到最近一个完整周期。")
            }
        }
    }

    @ViewBuilder private func report(_ result: ReconciliationPlan) -> some View {
        Section {
            Label(result.importCount == 0 ? "本次未发现新增流水" : "已保存本次对账", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(FolioTheme.positive).accessibilityIdentifier("reconciliation.saved")
            LabeledContent("新增流水", value: "\(result.newCount) 笔")
            let settlements = result.groups.reduce(0) { $0 + $1.settlementCount }
            if settlements > 0 { LabeledContent("其中核销资金跟踪", value: "\(settlements) 笔") }
            LabeledContent("关联凭证", value: "\(result.matches) 笔")
            let repeated = result.repeatedInSelection
            LabeledContent("账本已有", value: "\(result.duplicates - repeated) 笔")
            if repeated > 0 { LabeledContent("本批重复", value: "\(repeated) 笔") }
            LabeledContent("待确认", value: "\(result.pending) 笔")
        } footer: {
            Text("待确认流水不影响余额。可在账单导入页继续核对，或在导入记录中按来源撤销。")
        }
        let current = due == reviewedDue ? due : nil
        CoverageSection(items: coverage(result, for: current), target: result.input.choices.period ?? current?.period)
        if current != nil {
            Section {
                Button("确认本期已核对的来源") { completion = true }
                    .accessibilityIdentifier("reconciliation.confirmSources")
            } footer: {
                Text("仅预选已覆盖整期且没有异常的来源。请核实后再标记完成，其他来源会继续提醒。")
            }
        }
        Button("继续选择账单") { clearSelection() }
    }

    private func coverage(_ plan: ReconciliationPlan?, for due: ReconciliationDue?) -> [ReconciliationCoverage] {
        guard let snapshot else { return [] }
        return ledger.reconciliation.coverage(for: plan, due: due, inbox: snapshot.imports)
    }

    private func covered(_ due: ReconciliationDue) -> Set<StatementSource> {
        guard let finished, reviewedDue == due else { return [] }
        return Set(coverage(finished, for: due).filter(\.canSuggest).map(\.source)).intersection(due.sources)
    }

    private func choose() {
        #if DEBUG
            if ledger.isolatedFixture != nil, let encoded = ProcessInfo.processInfo.environment["FOLIO_TEST_STATEMENT"],
                let data = Data(base64Encoded: encoded)
            {
                var urls = [URL]()
                do {
                    let files = try JSONDecoder().decode([String].self, from: data)
                    for text in files {
                        let archive = text.hasPrefix("zip:") ? Data(base64Encoded: String(text.dropFirst(4))) : nil
                        let url = URL.temporaryDirectory.appending(
                            path: UUID().uuidString + (archive == nil ? ".csv" : ".zip"))
                        try (archive ?? Data(text.utf8)).write(to: url, options: .withoutOverwriting)
                        urls.append(url)
                    }
                    read(urls, temporary: true)
                } catch {
                    for url in urls { try? FileManager.default.removeItem(at: url) }
                    issue = ImportError.access.errorDescription
                }
                return
            }
        #endif
        picker = true
    }

    private func read(_ urls: [URL], shared: [SharedBatch] = [], temporary: Bool = false) {
        issue = nil
        reading = Task {
            defer {
                #if DEBUG
                    if temporary { for url in urls { try? FileManager.default.removeItem(at: url) } }
                #endif
                reading = nil
            }
            do {
                let batch: StatementBatchReader
                if shared.isEmpty {
                    batch = try await StatementBatchReader.prepare(urls)
                } else {
                    batch = try await ledger.inbox.statements(shared)
                }
                try Task.checkCancellation()
                accept(batch)
            } catch {
                if !Task.isCancelled {
                    issue = FolioIssue.file.message(error)
                }
            }
        }
    }

    private func accept(_ batch: StatementBatchReader) {
        guard let result = batch.result else {
            pending = batch
            return
        }
        pending = nil
        selection = Selection(documents: result.documents, files: result.files)
    }

    private func unlock(_ batch: StatementBatchReader, password: String) {
        guard reading == nil else { return }
        issue = nil
        reading = Task {
            defer { reading = nil }
            do {
                let next = try await batch.unlocking(password: password)
                try Task.checkCancellation()
                accept(next)
            } catch {
                guard !Task.isCancelled else { return }
                issue = FolioIssue.archive.message(error)
            }
        }
    }

    private func preview() async {
        guard let expected = request, let selection else { return }
        issue = nil
        do {
            let result = try await ledger.previewReconciliation(selection.documents, choices: expected.choices)
            guard !Task.isCancelled, request == expected else { return }
            plan = result
        } catch {
            guard !Task.isCancelled, request == expected else { return }
            issue = messageForLedgerError(error)
        }
    }

    private func save(_ shown: ReconciliationPlan) {
        guard mode == .standard, ready, let selection, plan?.id == shown.id, !saving else { return }
        let reminder = due
        saving = true
        Task {
            defer { saving = false }
            do {
                if shown.importCount > 0 { try await ledger.commitReconciliation(shown) }
                finished = shown
                if let reminder, shown.input.choices.period == nil || shown.input.choices.period == reminder.period {
                    reviewedDue = reminder
                    if shown.documents.contains(where: { $0.declaredPeriod != nil }) {
                        do {
                            try ledger.updateReconciliation { schedule, inbox in
                                schedule.record(shown, for: reminder, inbox: inbox, today: BusinessDay.local(.now))
                            }
                        } catch {
                            issue = "对账已完成，未能保存文件覆盖范围。请手动核对本期进度，无需再次入账。"
                        }
                    }
                }
                if let item = selection.mailItem {
                    do { try ledger.mailSync.dismiss(item, in: ledger) } catch {
                        issue = "对账已完成。待处理邮件未移除，请返回邮箱核对，无需再次入账。"
                    }
                }
                await ledger.inbox.remove(shown.removableFiles(selection.files))
            } catch {
                issue = "账本已变化或暂时无法保存，请重新核对。"
                plan = nil
            }
        }
    }

    private func clearSelection() {
        pending = nil
        plan = nil
        finished = nil
        reviewedDue = nil
        selection = nil
        confirming = false
        choices = ReconciliationChoices(period: due?.period)
        issue = nil
    }
}

private struct ArchivePasswordForm: View {
    let number: Int
    let count: Int
    let bytes: Int
    let busy: Bool
    let issue: String?
    let unlock: (String) -> Void
    let cancel: () -> Void
    @State private var password = ""

    var body: some View {
        Section {
            Label("第 \(number) 份文件，共 \(count) 份", systemImage: "doc.zipper")
                .font(.headline)
            SecureField("ZIP 解压密码", text: $password)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .privacySensitive().disabled(busy)
                .submitLabel(.continue).onSubmit(submit)
                .accessibilityIdentifier("reconciliation.password")
            if let issue { Text(issue).font(.subheadline).foregroundStyle(FolioTheme.danger) }
            if busy {
                ProgressView("正在本机解压")
            } else {
                Button("解压并继续", action: submit)
                    .disabled(password.isEmpty).accessibilityIdentifier("reconciliation.unlock")
            }
        } header: {
            Text("加密 ZIP · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
        } footer: {
            Text("请填写导出账单时收到的解压密码。密码仅用于本次解压，不保存、不上传。全部文件解锁后再一起核对。")
        }
        Button("重新选择账单") {
            password = ""
            cancel()
        }.disabled(busy)
    }

    private func submit() {
        guard !busy, !password.isEmpty else { return }
        let value = password
        password = ""
        unlock(value)
    }
}
