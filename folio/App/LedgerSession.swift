import Foundation
import Observation
import UIKit

@MainActor @Observable
final class LedgerSession {
    /// Foreground App Intents and the SwiftUI scene share the same store and restore boundary.
    static let live = LedgerSession()

    enum State {
        case loading
        case ready(LedgerSnapshot)
        case locked
        case unavailable(String)
    }

    private(set) var state: State = .loading
    private(set) var saving = false
    private(set) var canRecover = false
    private(set) var ledgerIdentity = UUID()
    @ObservationIgnored private var restoration: Task<Void, Error>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    private var store: LedgerStore?
    private var generation = UUID()
    @ObservationIgnored private var workspace: AgentWorkspace?
    @ObservationIgnored var agentApproval: AgentApproval?
    @ObservationIgnored var ruleSessionID = UUID()
    @ObservationIgnored var rulePermit: RulePermit?
    @ObservationIgnored weak var postingPermit: RulePermit?
    @ObservationIgnored var ruleClock = RuleClock()
    private let file: URL
    let preferences: UserDefaults
    // The isolated practice ledger is only presented inside the authenticated app.
    @ObservationIgnored private(set) lazy var appLock = AppLock(preferences: isPractice ? nil : preferences)
    var shortcut: ShortcutRequest?
    let inbox = ShareInbox()
    let mailSync = MailSync()
    let paymentInbox = PaymentNoticeInbox()
    private(set) var reconciliation = ReconciliationSchedule()
    let agent = AgentSession()
    let habits = HabitSession()
    let finances = FinancialAnalysisSession()
    @ObservationIgnored private(set) lazy var models = ModelSession(vault: ModelVault(ledger: file))
    @ObservationIgnored private var mail: MailboxService?

    #if DEBUG
        @ObservationIgnored private var practice: AgentDemo?
        @ObservationIgnored private(set) var isolatedFixture: UUID?
        @ObservationIgnored var simulatedMailbox: MailboxService.Factory?
        private var isPractice: Bool { practice != nil }
        private var snapshotDay: Date { practice?.day ?? Date() }
    #else
        private var isPractice: Bool { false }
        private var snapshotDay: Date { Date() }
    #endif

    var acceptsShares: Bool { !isPractice }

    // A concurrent import can occupy the writer while a new sheet opens.
    // Drafts only need the existing binding and never authorize a ledger write.
    var manualDraftWorkspace: AgentWorkspace? {
        guard acceptsShares, UIApplication.shared.isProtectedDataAvailable, !appLock.isLocked,
            restoration == nil, case .ready = state, !preferences.bool(forKey: "maskAmounts")
        else { return nil }
        return workspace
    }

    /// Cold delivery can read an existing grant, but must not create a ledger,
    /// reopen a locked session, or cross the boundary of an in-flight restore.
    func noticeWorkspace() throws -> AgentWorkspace? {
        guard acceptsShares, UIApplication.shared.isProtectedDataAvailable, restoration == nil,
            !preferences.bool(forKey: "maskAmounts")
        else { return nil }
        appLock.refreshProtection()
        guard !appLock.isLocked else { return nil }
        switch state {
        case .locked, .unavailable: return nil
        case .loading: return try AgentWorkspace.existing(beside: file)
        case .ready:
            guard let workspace, try AgentWorkspace.existing(beside: file)?.binding == workspace.binding else {
                return nil
            }
            return workspace
        }
    }

    func mailboxService() throws -> MailboxService {
        guard acceptsShares, case .ready(let snapshot) = state else { throw MailboxError.stale }
        let binding = try reviewWorkspace(for: snapshot.revision).binding
        if let mail, mail.binding == binding { return mail }
        let service: MailboxService
        #if DEBUG
            if isolatedFixture != nil || file != URL.applicationSupportDirectory.appending(path: "folio/ledger.sqlite")
            {
                service = MailboxService(
                    binding: binding, factory: simulatedMailbox ?? { _ in try MailboxService.exampleStream() })
            } else {
                service = MailboxService(binding: binding)
            }
        #else
            service = MailboxService(binding: binding)
        #endif
        mail = service
        return service
    }

    private func closeMailbox() {
        mailSync.clear()
        if let mail { Task { try? await mail.invalidate() } }
        mail = nil
    }

    var shareRoot: URL? {
        #if DEBUG
            // Unit tests and synthetic UI ledgers must never consume personal shares.
            if isolatedFixture != nil || file != URL.applicationSupportDirectory.appending(path: "folio/ledger.sqlite")
            {
                return file.deletingLastPathComponent().appending(path: "test-incoming")
            }
        #endif
        return nil
    }

    var modelBinding: UUID? {
        guard case .ready = state, !saving else { return nil }
        return workspace?.binding
    }

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            let fixtureID = environment["FOLIO_TEST_LEDGER"].flatMap(UUID.init(uuidString:))
            let testHost = environment["XCTestConfigurationFilePath"] != nil
            if let id = fixtureID ?? (testHost ? UUID() : nil) {
                file = URL.temporaryDirectory.appending(path: "folio-tests/\(id.uuidString)/ledger.sqlite")
                // Relaunches keep a fixture's mask setting without touching the app's standard defaults.
                preferences = UserDefaults(suiteName: "folio.tests.\(id.uuidString)") ?? .standard
                models = ModelSession(vault: ModelVault(ledger: file), transport: ModelUITestTransport())
                isolatedFixture = id
                return
            }
        #endif
        preferences = .standard
        file = URL.applicationSupportDirectory.appending(path: "folio/ledger.sqlite")
    }

    #if DEBUG
        init(
            file: URL, modelTransport: (any ModelTransport)? = nil, preferences: UserDefaults? = nil,
            challenge: AppLock.Challenge? = nil
        ) {
            self.file = file
            self.preferences = preferences ?? UserDefaults(suiteName: "folio.tests.\(UUID().uuidString)") ?? .standard
            if let challenge { appLock = AppLock(preferences: self.preferences, challenge: challenge) }
            if let modelTransport {
                models = ModelSession(vault: ModelVault(ledger: file), transport: modelTransport)
            }
        }

        init(practice: AgentDemo, preferences: UserDefaults) {
            self.practice = practice
            file = practice.file
            self.preferences = preferences
        }
    #endif

    func enterBackground() {
        if appLock.enabled { lock() } else { appLock.relock() }
    }

    func unlockApp() async {
        guard UIApplication.shared.isProtectedDataAvailable, await appLock.unlock() else { return }
        await load()
    }

    func load() async {
        guard UIApplication.shared.isProtectedDataAvailable else {
            lock()
            return
        }
        appLock.refreshProtection()
        guard !appLock.isLocked else { return }
        let token = generation
        if let restoration { _ = await restoration.result }
        if let closing { await closing.value }
        guard generation == token, !appLock.isLocked, !saving else { return }
        closing = nil
        guard UIApplication.shared.isProtectedDataAvailable else {
            lock()
            return
        }
        // A cold shortcut may arrive while the scene is opening the database.
        if let loading { return await loading.value }
        let task = Task { await reload(token: token) }
        loading = task
        await task.value
        if token == generation { loading = nil }
    }

    private func reload(token: UUID) async {
        guard token == generation else { return }
        if store == nil && !canRecover { state = .loading }
        do {
            let db: LedgerStore
            if let store {
                db = store
            } else {
                let active = try await LedgerLocation(primary: file).activeFile()
                guard token == generation else { return }
                db = try await LedgerStore.open(at: active)
                guard token == generation else {
                    try? await db.close()
                    return
                }
            }
            let data = try await db.snapshot(on: snapshotDay)
            guard token == generation else { return }
            canRecover = false
            store = db
            publish(data)
        } catch {
            guard token == generation else { return }
            showFailure(error)
        }
    }

    func previewImport(_ document: StatementDocument, options: ImportOptions) async throws -> ImportPreview {
        guard let store, !saving else { throw ImportError.stale }
        let token = generation
        let scope = try? currentRuleScope()
        let time = ruleClock.read()
        let preview = try await store.queue.read { db in
            var value = try ImportQueries.preview(db, document: document, options: options)
            if let scope, time.reliable, value.newCount > 0 {
                let rules = try RuleRegistry(db, now: time.seconds)
                value.ruleNotices = try rules.notices(for: value, binding: scope.binding, in: db)
                if value.automaticCount > 0 { value.ruleScope = scope }
            }
            return value
        }
        guard token == generation else { throw ImportError.stale }
        return preview
    }

    func previewReconciliation(
        _ documents: [StatementDocument], choices: ReconciliationChoices = .init()
    ) async throws -> ReconciliationPlan {
        guard acceptsShares, let store else { throw ImportError.stale }
        let scope = try currentRuleScope()
        let time = ruleClock.read()
        guard time.reliable else { throw ImportError.stale }
        let plan = try await store.queue.read { db in
            let input = try ReconciliationInput(documents: documents, choices: choices, scope: scope)
            return try input.preview(db, now: time.seconds)
        }
        try Task.checkCancellation()
        guard try currentRuleScope() == scope else { throw ImportError.stale }
        return plan
    }

    func commitReconciliation(_ plan: ReconciliationPlan) async throws {
        guard acceptsShares, plan.importCount > 0 else { throw ImportError.noChanges }
        try await withRulePermission(plan.input.scope) { store, permit in
            try await store.commitReconciliation(plan, permit: permit)
        }
    }

    func reconciliationStatus(for snapshot: LedgerSnapshot) -> ReconciliationStatus {
        let agenda = agenda(for: snapshot)
        var status = reconciliation.status(
            on: BusinessDay.local(.now), inbox: snapshot.imports, incoming: agenda.incoming)
        // An unreadable or partially scanned source is a qualifier, not an
        // invented transaction that would inflate the inbox badge.
        status.incomplete = agenda.warnings || agenda.matching
        return status
    }

    func updateReconciliation(_ change: (inout ReconciliationSchedule, ImportInbox) throws -> Void) throws {
        guard acceptsShares, case .ready(let snapshot) = state else { throw ImportError.stale }
        let scope = try currentRuleScope()
        let location = try reviewWorkspace(for: scope.revision)
        var next = reconciliation
        try change(&next, snapshot.imports)
        guard next.cadence == .off || !next.sources.isEmpty else { throw ImportError.invalidChoice }
        try next.persist(in: location)
        reconciliation = next
    }

    func prepareInboxStatement(_ document: StatementDocument, limits: ReceiptLimits) async throws -> InboxStatementPlan
    {
        let scope = try currentRuleScope()
        let time = ruleClock.read()
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        guard let store, time.reliable else { throw ImportError.stale }
        let preview = try await store.queue.read { db in
            try document.inboxPreview(db, limits: limits, scope: scope, now: time.seconds)
        }
        try Task.checkCancellation()
        guard try currentRuleScope() == scope, .now < deadline else { throw ImportError.stale }
        return InboxStatementPlan(
            preview: preview, limits: limits, scope: scope, issued: time.seconds, deadline: deadline)
    }

    func previewReceipts(_ batch: ReceiptBatch) async throws -> ReceiptPlan {
        guard let store, try currentRuleScope() == batch.scope else { throw ImportError.stale }
        let time = ruleClock.read()
        guard time.reliable else { throw ImportError.stale }
        let plan = try await store.queue.read { db in try batch.plan(in: db, now: time.seconds) }
        try Task.checkCancellation()
        guard try currentRuleScope() == batch.scope, batch.valid else { throw ImportError.stale }
        return plan
    }

    func postingBook() async throws -> PostingBook {
        guard acceptsShares, let store, case .ready(let snapshot) = state else { throw ImportError.stale }
        let scope = try currentRuleScope()
        let workspace = try reviewWorkspace(for: scope.revision)
        let policy = try PostingPolicy.read(in: workspace)
        let time = ruleClock.read()
        let history = try await store.queue.read { db in try PostingHistory(db, now: time.seconds) }
        try Task.checkCancellation()
        guard try currentRuleScope() == scope, try PostingPolicy.read(in: workspace) == policy
        else { throw ImportError.stale }
        let familiar = FamiliarMerchants(
            entries: snapshot.entries, evidence: snapshot.imports.linked.values.flatMap { $0 })
        return PostingBook(
            scope: scope, policy: policy, accounts: ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts),
            familiar: familiar, history: history, now: time.seconds,
            trusted: time.reliable && time.seconds >= max(history.lastPosting, policy.changed))
    }

    func ruleBook() async throws -> RuleBook {
        guard let store, case .ready(let snapshot) = state else { throw AgentFailure.stale }
        let scope = try currentRuleScope()
        let time = ruleClock.read()
        let book = try await store.queue.read { db in
            try RuleRegistry(db, now: time.seconds).book(snapshot, scope: scope, clockValid: time.reliable)
        }
        try Task.checkCancellation()
        guard try currentRuleScope() == scope else { throw AgentFailure.stale }
        return book
    }

    func ruleSuggestions(scope: RuleScope, preferences: HabitPreferences) async throws -> [RuleSuggestion] {
        guard preferences.enabled, let store, case .ready(let snapshot) = state,
            try currentRuleScope() == scope, preferences.binding == scope.binding
        else { throw AgentFailure.stale }
        let time = ruleClock.read()
        return try await store.queue.read { db in
            try Task.checkCancellation()
            let registry = try RuleRegistry(db, now: time.seconds)
            guard time.reliable, time.seconds >= registry.lastAction else { throw AgentFailure.stale }
            let choices = try CategoryChoice.current(in: db, now: time.seconds)
            try Task.checkCancellation()
            return RuleBook.suggestions(
                in: snapshot, scope: scope, versions: registry.versions, now: time.seconds,
                choices: choices, preferencesID: preferences.version
            ).filter(preferences.permits)
        }
    }

    func retainedImportEntries(_ batchID: String, revision: UUID) async throws -> Set<String> {
        guard let store, !saving, case .ready(let snapshot) = state, snapshot.revision == revision else {
            throw ImportError.stale
        }
        let retained = try await store.retainedImportEntries(batchID)
        guard !saving, case .ready(let updated) = state, updated.revision == revision else {
            throw ImportError.stale
        }
        return retained
    }

    func save(_ action: (LedgerStore) async throws -> Void) async throws {
        guard !saving else { throw LedgerError.busy }
        guard !appLock.isLocked, let store, UIApplication.shared.isProtectedDataAvailable else {
            throw LedgerError.inconsistentData
        }
        try Task.checkCancellation()
        // Ignore any earlier refresh that finishes after this write.
        let token = beginWrite()
        defer { if generation == token { saving = false } }
        try await action(store)
        // The commit succeeded. A read failure must never invite the user to post it again.
        guard generation == token else { return }
        do {
            let data = try await store.snapshot(on: snapshotDay)
            guard generation == token else { return }
            publish(data)
        } catch {
            guard generation == token else { return }
            showFailure(error)
        }
    }

    private func publish(_ data: LedgerSnapshot) {
        finances.clear()
        habits.clear()
        models.clear()
        agent.clear()
        // Establish the baseline before the first import. An unavailable device
        // cache must never prevent opening or saving the user's ledger.
        if workspace == nil {
            workspace = try? AgentWorkspace.current(beside: file, existing: data.imports.batches)
            reconciliation = workspace.map(ReconciliationSchedule.load) ?? .init()
            if let workspace { mailSync.restore(workspace, in: self) }
        }
        state = .ready(data)
        refreshPaymentInbox()
    }

    func reviewWorkspace(for revision: UUID) throws -> AgentWorkspace {
        guard !appLock.isLocked, case .ready(let current) = state, current.revision == revision, !saving,
            !preferences.bool(forKey: "maskAmounts"), UIApplication.shared.isProtectedDataAvailable
        else { throw AgentFailure.stale }
        if workspace == nil {
            workspace = try AgentWorkspace.current(beside: file, existing: current.imports.batches)
        }
        guard let workspace else { throw AgentFailure.invalidCheckpoint }
        return workspace
    }

    /// Stopping a rule must stay possible during a long import. Use the
    /// already-bound device directory only, without starting a second write.
    func postingWorkspaceToStop(binding: UUID) throws -> AgentWorkspace {
        guard acceptsShares, case .ready(let snapshot) = state, let workspace,
            workspace.binding == binding, UIApplication.shared.isProtectedDataAvailable,
            !preferences.bool(forKey: "maskAmounts"),
            try AgentWorkspace.current(beside: file, existing: snapshot.imports.batches) == workspace
        else { throw ImportError.stale }
        return workspace
    }

    func actionBook() async throws -> AgentActionBook {
        guard case .ready(let snapshot) = state, let store else { throw AgentFailure.stale }
        let workspace = try reviewWorkspace(for: snapshot.revision)
        let device = try await AgentTaskStore.open(workspace)
        defer { try? device.close() }
        let recovered = try await store.reconcileAgentSteps(device)
        let book = try await store.actionBook(for: snapshot, binding: workspace.binding, recovered: recovered)
        try Task.checkCancellation()
        _ = try verifyActionScope(revision: snapshot.revision, binding: workspace.binding)
        return book
    }

    func verifyActionScope(revision: UUID, binding: UUID) throws -> AgentWorkspace {
        let local = try reviewWorkspace(for: revision)
        guard local.binding == binding, case .ready(let data) = state else { throw AgentFailure.stale }
        let current = try AgentWorkspace.current(beside: file, existing: data.imports.batches)
        guard local == current else {
            workspace = nil
            throw AgentFailure.stale
        }
        return local
    }

    struct Review: Identifiable, Sendable {
        let id = UUID()
        let summary: BackupSummary
        let recovering: Bool
        fileprivate let data: Data
        fileprivate let generation: UUID
    }

    var recoveryVault: RecoveryVault { RecoveryVault(ledgerFile: file) }

    func exportBackup(password: String) async throws -> Data {
        guard !appLock.isLocked, let store, !saving else { throw BackupError.stale }
        let token = generation
        let data = try await LedgerBackup.export(store, password: password)
        guard generation == token else { throw BackupError.stale }
        return data
    }

    func reviewBackup(_ data: Data, password: String) async throws -> Review {
        guard !appLock.isLocked, !saving, store != nil || canRecover else { throw BackupError.stale }
        let token = generation
        let recovering = store == nil
        let summary = try await LedgerBackup.preview(data, password: password)
        guard token == generation, recovering == (store == nil) else { throw BackupError.stale }
        return Review(summary: summary, recovering: recovering, data: data, generation: token)
    }

    func restoreBackup(_ review: Review, password: String) async throws {
        guard !appLock.isLocked, !saving, review.generation == generation, review.recovering == (store == nil),
            UIApplication.shared.isProtectedDataAvailable
        else { throw BackupError.stale }
        let vault = recoveryVault
        let location = LedgerLocation(primary: file)
        if review.recovering {
            guard canRecover else { throw BackupError.stale }
            let token = beginWrite()
            defer { if token == generation { saving = false } }
            try await runRestore {
                try await LedgerBackup.recover(review.data, password: password, at: location)
            }
            guard token == generation else { return }
            saving = false
            await load()
            guard token == generation else { return }
        } else {
            try await save { store in
                try await self.runRestore {
                    try await LedgerBackup.restore(review.data, password: password, to: store, recovery: vault)
                }
            }
        }
        if case .ready = state { ledgerIdentity = UUID() }
    }

    private func runRestore(_ work: @Sendable @escaping () async throws -> Void) async throws {
        shortcut = nil
        paymentInbox.clear()
        invalidateRules()
        inbox.clear()
        models.clear(forgetSettings: true)
        agent.clear()
        let previousMail = mail ?? workspace.map { MailboxService(binding: $0.binding) }
        mailSync.clear(retire: self === LedgerSession.live)
        mail = nil
        try AgentWorkspace.invalidate(beside: file)
        workspace = nil
        let task = Task {
            try await previousMail?.invalidate()
            try Task.checkCancellation()
            try await work()
        }
        restoration = task
        defer { restoration = nil }
        try await task.value
        // A replaced ledger has a new binding. Never reconnect the old mailbox.
        try? await previousMail?.invalidate(forget: true)
    }

    private func beginWrite() -> UUID {
        // The report is inaccessible while saving. Keep it for a rejected edit,
        // which may finish without a new snapshot or an intervening view update.
        models.clear()
        generation = UUID()
        loading = nil
        saving = true
        return generation
    }

    /// State is locked immediately. Callers removing a temporary ledger must
    /// wait for the old database queue to relinquish its files.
    @discardableResult
    func lock() -> Task<Void, Never> {
        appLock.relock()
        shortcut = nil
        paymentInbox.clear()
        closeMailbox()
        inbox.clear()
        reconciliation = .init()
        finances.clear()
        invalidateRules()
        models.clear(forgetSettings: true)
        agentApproval?.invalidate()
        agentApproval = nil
        restoration?.cancel()
        agent.clear()
        workspace = nil
        canRecover = false
        generation = UUID()
        let opening = loading
        opening?.cancel()
        loading = nil
        saving = false
        state = .locked
        let previous = store
        store = nil
        let lastClose = closing
        let task = Task<Void, Never> {
            await lastClose?.value
            await opening?.value
            try? await previous?.close()
        }
        closing = task
        return task
    }

    private func showFailure(_ error: Error) {
        shortcut = nil
        paymentInbox.clear()
        closeMailbox()
        workspace = nil
        finances.clear()
        invalidateRules()
        models.clear(forgetSettings: true)
        agent.clear()
        store = nil
        canRecover = false
        switch error {
        case LedgerStore.OpenError.unsupportedVersion:
            state = .unavailable("账本来自更新版本的 folio。请升级应用后再打开。")
        case LedgerStore.OpenError.unrecognizedDatabase, LedgerError.inconsistentData:
            canRecover = true
            state = .unavailable("无法识别账本结构。原文件已保留，可以从备份恢复到新位置。")
        case let error where LedgerStore.isDamaged(error):
            canRecover = true
            state = .unavailable("本地账本可能已损坏。原文件已保留，可以从备份恢复到新位置。")
        default:
            state = .unavailable("请检查设备是否已解锁，以及存储空间是否充足。原账本会保留。")
        }
    }
}
