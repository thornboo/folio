import SwiftUI

enum LedgerDestination: Hashable {
    case plan
    case savingsGoal(String)
    case wishlist
    case wish(String)
    case imports
    case importHistory
    case agent
    case questions
    case analysis(FinancialPage)
    case outlook(Int)
    case budgets
    case expenses
    case corrections
    case openingGuide
    case ledgerMigration
    case merchants
    case health
    case subscriptions
    case wishImpact(String)
    #if DEBUG
        case agentDemo
    #endif
    case models
    case privacy
    case rules
    case backup
    case settings
    case smallSpending(String?)
    case history(HistoryScope)
    case balances
    case balance(String)
    case funds(String?)
    case financing(String?)
    case financingPlan(String)
    case credit(String)
    case statement(String, String)
}

enum PlanSegment: String, CaseIterable, Hashable {
    case budget = "资金计划"
    case savings = "储蓄"
    case wishes = "心愿单"
}

enum LedgerSheet: Identifiable {
    case planningSettings
    case addBill
    case bill(PlannedBill)
    case trial
    case account(AccountKind)
    case settings(String)
    case record(String?, draft: SpokenExpense? = nil)
    case editEntry(LedgerEntry, Bool)
    case close(String)
    case repay(String, String)
    case newFinancing(cardID: String?, statementID: String? = nil)
    case detail(LedgerEntry)

    func requiresVisibleAmounts(in snapshot: LedgerSnapshot) -> Bool {
        switch self {
        case .planningSettings, .bill, .trial, .editEntry, .close, .repay, .newFinancing:
            true
        case .settings(let id):
            snapshot.creditAccounts.contains { $0.id == id }
        case .record(_, let draft):
            draft != nil
        case .account, .addBill, .detail:
            false
        }
    }

    var id: String {
        switch self {
        case .planningSettings: "planning.settings"
        case .addBill: "planning.add"
        case .bill(let bill): "planning.\(bill.id)"
        case .trial: "planning.trial"
        case .account(let kind): "account.\(kind.rawValue)"
        case .settings(let id): "settings.\(id)"
        case .record(let id, _): "record.\(id ?? "")"
        case .editEntry(let entry, _): "edit.\(entry.id)"
        case .close(let id): "close.\(id)"
        case .repay(_, let id): "repay.\(id)"
        case .newFinancing(let card, let bill): "financing.\(card ?? "").\(bill ?? "")"
        case .detail(let entry): entry.id
        }
    }
}

struct ContentView: View {
    let snapshot: LedgerSnapshot
    @Environment(LedgerSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @AppStorage("maskAmounts") private var hidden = false
    @AppStorage("smallExpenseLimitFen") private var smallLimit = SmallSpending.defaultLimit

    @State private var selectedTab: FolioTab = .home
    @State private var planSegment: PlanSegment = .budget
    @State private var route: LedgerSheet?
    @State private var homePath: [LedgerDestination] = []
    @State private var activityPath: [LedgerDestination] = []
    @State private var planPath: [LedgerDestination] = []
    @State private var walletPath: [LedgerDestination] = []
    @State private var retry = 0
    @State private var lastRetry = 0

    private struct ReviewRequest: Equatable {
        let revision: UUID
        let limit: Int
        let manual: Bool
        let retry: Int
    }

    private var shortcutID: UUID? {
        guard phase == .active, !session.saving, route == nil else { return nil }
        return session.shortcut?.id
    }

    private func openShortcut() {
        guard let id = shortcutID, let destination = session.takeShortcut(id) else { return }
        switch destination {
        case .entry(let draft):
            route = snapshot.isEmpty ? .account(.bank) : .record(nil, draft: draft)
        case .inbox:
            if snapshot.isEmpty {
                homePath = []
            } else {
                if activityPath.last != .imports { activityPath.append(.imports) }
                selectedTab = .activity
            }
        case .overview:
            homePath = []
            selectedTab = .home
        }
    }

    private var inboxRequest: [UUID]? {
        guard phase == .active, !hidden, session.acceptsShares else { return nil }
        if let active = session.inbox.activeRequest { return active }
        guard !session.saving else { return nil }
        return [snapshot.revision, session.inbox.refreshID]
    }

    private var reviewRequest: ReviewRequest? {
        guard phase == .active, !hidden, !session.saving, !snapshot.isEmpty else { return nil }
        #if DEBUG
            guard activityPath.last != .agentDemo else { return nil }
        #endif
        let manual = activityPath.last == .agent
        guard manual || snapshot.imports.batches.contains(where: { !$0.undone }) else { return nil }
        return ReviewRequest(revision: snapshot.revision, limit: smallLimit, manual: manual, retry: retry)
    }

    private var habitRevision: UUID? {
        guard phase == .active, !hidden, !session.saving, !snapshot.isEmpty else { return nil }
        return snapshot.revision
    }

    private var analysisRequest: FinancialAnalysis.Key? {
        guard let revision = habitRevision else { return nil }
        return FinancialAnalysis.Key(revision: revision, day: snapshot.plan.window.today, limitFen: Int64(smallLimit))
    }

    var body: some View {
        Group {
            // Keep the same stack while the first account is saved in the guide.
            if snapshot.isEmpty || homePath.first == .openingGuide {
                NavigationStack(path: $homePath) {
                    OnboardingHomeView(
                        snapshot: snapshot,
                        present: { route = $0 },
                        push: { homePath.append($0) }
                    )
                    .navigationDestination(for: LedgerDestination.self) { destination in
                        destinationView(destination, path: $homePath)
                    }
                }
            } else {
                nativeTabView
            }
        }
        .accessibilityHidden(phase != .active)
        .overlay {
            if phase != .active {
                FolioTheme.canvas.ignoresSafeArea().transition(.identity)
            }
        }
        .onChange(of: shortcutID, initial: true) { openShortcut() }
        .onChange(of: hidden) {
            if hidden {
                session.mailSync.cancel()
                session.inbox.clear()
                session.paymentInbox.clear()
                session.finances.clear()
                session.invalidateRules()
                session.models.clear()
            } else {
                session.refreshPaymentInbox()
            }
        }
        .task(id: inboxRequest) {
            guard inboxRequest != nil else { return }
            await session.inbox.load(in: session, snapshot: snapshot)
            if !Task.isCancelled, phase == .active, !hidden { session.mailSync.start(in: session) }
        }
        .task(id: analysisRequest) {
            // A single inactive window must not clear another window's report.
            guard !Task.isCancelled, let request = analysisRequest else { return }
            await session.finances.refresh(request, in: session)
        }
        .task(id: habitRevision) {
            guard !Task.isCancelled else { return }
            guard habitRevision != nil else {
                session.habits.clear()
                return
            }
            await session.habits.refresh(in: session)
        }
        .task(id: reviewRequest) {
            guard !Task.isCancelled else { return }
            guard let request = reviewRequest else {
                session.agent.clear()
                return
            }
            do {
                let workspace = try session.reviewWorkspace(for: request.revision)
                let restart = request.manual && lastRetry != request.retry
                lastRetry = request.retry
                await session.agent.run(
                    .ledger(snapshot, workspace, includingHistory: request.manual),
                    limitFen: Int64(request.limit), restart: restart)
            } catch {
                session.agent.unavailable()
            }
        }
        .sheet(item: $route) { selection in
            AmountVisibilityGate(required: selection.requiresVisibleAmounts(in: snapshot)) {
                sheetView(selection)
            }
        }
    }

    private var nativeTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(FolioTab.home.title, systemImage: FolioTab.home.symbol, value: FolioTab.home) {
                NavigationStack(path: $homePath) {
                    HomeTabView(
                        snapshot: snapshot,
                        hidden: $hidden,
                        present: { route = $0 },
                        push: { homePath.append($0) },
                        switchTab: { tab, segment in
                            if let segment { planSegment = segment }
                            selectedTab = tab
                        }
                    )
                    .navigationDestination(for: LedgerDestination.self) { destination in
                        destinationView(destination, path: $homePath)
                            .toolbar(.hidden, for: .tabBar)
                    }
                }
            }

            Tab(FolioTab.activity.title, systemImage: FolioTab.activity.symbol, value: FolioTab.activity) {
                NavigationStack(path: $activityPath) {
                    ActivityTabView(
                        snapshot: snapshot,
                        hidden: $hidden,
                        smallLimit: $smallLimit,
                        present: { route = $0 },
                        push: { activityPath.append($0) }
                    )
                    .accessibilityHidden(route != nil)
                    .navigationDestination(for: LedgerDestination.self) { destination in
                        destinationView(destination, path: $activityPath)
                            .toolbar(.hidden, for: .tabBar)
                    }
                }
            }
            .badge(hidden ? 0 : session.agenda(for: snapshot).count)

            Tab(FolioTab.plan.title, systemImage: FolioTab.plan.symbol, value: FolioTab.plan) {
                NavigationStack(path: $planPath) {
                    PlanTabView(
                        snapshot: snapshot,
                        hidden: $hidden,
                        segment: $planSegment,
                        present: { route = $0 }
                    )
                    .accessibilityHidden(route != nil)
                    .navigationDestination(for: LedgerDestination.self) { destination in
                        destinationView(destination, path: $planPath)
                            .toolbar(.hidden, for: .tabBar)
                    }
                }
            }

            Tab(FolioTab.wallet.title, systemImage: FolioTab.wallet.symbol, value: FolioTab.wallet) {
                NavigationStack(path: $walletPath) {
                    WalletTabView(
                        snapshot: snapshot,
                        hidden: $hidden,
                        present: { route = $0 },
                        push: { walletPath.append($0) }
                    )
                    .accessibilityHidden(route != nil)
                    .navigationDestination(for: LedgerDestination.self) { destination in
                        destinationView(destination, path: $walletPath)
                            .toolbar(.hidden, for: .tabBar)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func destinationView(_ destination: LedgerDestination, path: Binding<[LedgerDestination]>) -> some View {
        switch destination {
        case .smallSpending(let merchant):
            SmallSpendingView(snapshot: snapshot, merchant: merchant, hidden: $hidden, limit: $smallLimit) {
                route = .detail($0)
            }
        case .imports:
            ImportCenter(snapshot: snapshot, hidden: $hidden)
        case .importHistory:
            ImportCenter(snapshot: snapshot, hidden: $hidden, startAtHistory: true)
        case .questions:
            AmountVisibilityGate {
                LedgerQuestionView(snapshot: snapshot, hidden: $hidden)
            }
        case .analysis(let page):
            AmountVisibilityGate {
                FinancialAnalysisView(snapshot: snapshot, hidden: $hidden, page: page)
            }
        case .outlook(let days):
            AmountVisibilityGate {
                CashOutlookView(snapshot: snapshot, days: days)
            }
        case .budgets:
            AmountVisibilityGate { BudgetCenter() }
        case .expenses:
            ExpenseCenter()
        case .corrections:
            BatchCorrectionView()
        case .openingGuide:
            OpeningGuide()
        case .ledgerMigration:
            LegacyMigrationView()
        case .merchants:
            MerchantCenter()
        case .health:
            LedgerHealthView()
        case .subscriptions:
            AmountVisibilityGate { SubscriptionsView() }
        case .wishImpact(let id):
            AmountVisibilityGate {
                WishImpactView(snapshot: snapshot, wishID: id, hidden: $hidden)
            }
        case .agent:
            AmountVisibilityGate {
                #if DEBUG
                    AgentReviewView(
                        agent: session.agent, live: snapshot, retry: { retry += 1 },
                        demo: { path.wrappedValue.append(.agentDemo) }
                    )
                #else
                    AgentReviewView(agent: session.agent, live: snapshot, retry: { retry += 1 })
                #endif
            }
        #if DEBUG
            case .agentDemo:
                AmountVisibilityGate { AgentDemoView() }
        #endif
        case .models:
            ModelSettingsView()
        case .privacy:
            PrivacyPolicyView()
        case .rules:
            AmountVisibilityGate { ClassificationRulesView() }
        case .backup:
            BackupCenter(snapshot: snapshot)
        case .settings:
            SettingsView(snapshot: snapshot, hidden: $hidden, smallLimit: $smallLimit) { route = $0 }
        case .wishlist:
            WishlistView(snapshot: snapshot, hidden: $hidden)
        case .savingsGoal(let id):
            if let goal = snapshot.savings.goals.first(where: { $0.id == id }) {
                SavingsGoalDetail(goal: goal, snapshot: snapshot, hidden: $hidden) { route = .detail($0) }
            }
        case .wish(let id):
            if let wish = snapshot.wishes.first(where: { $0.id == id }) {
                WishDetail(wish: wish, snapshot: snapshot, hidden: $hidden) { route = .detail($0) }
            }
        case .plan:
            PlanView(snapshot: snapshot, hidden: $hidden) { route = $0 }
        case .history(let scope):
            let recordForAccount: (() -> Void)? = {
                if case .account(let id) = scope, snapshot.accounts.contains(where: { $0.id == id }) {
                    return { route = .record(id) }
                }
                return nil
            }()
            HistoryView(scope: scope, snapshot: snapshot, hidden: hidden, onRecord: recordForAccount) {
                route = .detail($0)
            }
            .toolbar {
                if case .all = scope {
                    Button("小额消费", systemImage: "chart.bar") { path.wrappedValue.append(.smallSpending(nil)) }
                        .accessibilityIdentifier("history.small")
                    Button("导入", systemImage: "tray.and.arrow.down") { path.wrappedValue.append(.imports) }
                        .accessibilityIdentifier("history.imports")
                }
                if case .account(let id) = scope, snapshot.accounts.contains(where: { $0.id == id }) {
                    CreditVisibilityButton(hidden: $hidden)
                    NavigationLink("对账", value: LedgerDestination.balance(id))
                        .accessibilityIdentifier("account.balance")
                    Button("设置") { route = .settings(id) }
                        .accessibilityIdentifier("account.settings")
                }
            }
        case .balances:
            AmountVisibilityGate { BalanceCenter(snapshot: snapshot) }
        case .funds(let accountID):
            AmountVisibilityGate {
                FundCenter(snapshot: snapshot, accountID: accountID) { route = .detail($0) }
            }
        case .financing(let cardID):
            AmountVisibilityGate {
                FinancingCenter(snapshot: snapshot, cardID: cardID) { route = $0 }
            }
        case .financingPlan(let id):
            AmountVisibilityGate {
                FinancingDetail(snapshot: snapshot, planID: id)
            }
        case .balance(let id):
            if let account = snapshot.balanceAccounts.first(where: { $0.id == id }) {
                AmountVisibilityGate {
                    BalanceReviewView(snapshot: snapshot, account: account) { route = $0 }
                }
            }
        case .credit(let id):
            if let card = credit(id) {
                CreditAccountView(card: card, snapshot: snapshot, hidden: $hidden) { route = $0 }
            }
        case .statement(let accountID, let statementID):
            if let card = credit(accountID), let bill = card.statements.first(where: { $0.id == statementID }) {
                CreditStatementView(
                    card: card, bill: bill, snapshot: snapshot, hidden: $hidden, present: { route = $0 }
                )
            }
        }
    }

    @ViewBuilder
    private func sheetView(_ selection: LedgerSheet) -> some View {
        switch selection {
        case .planningSettings:
            PlanningEditor(plan: snapshot.plan)
        case .addBill:
            BillEditor(accounts: snapshot.accounts)
        case .bill(let bill):
            BillSettlement(bill: bill, snapshot: snapshot)
        case .trial:
            PurchaseTrial(snapshot: snapshot)
        case .account(let kind):
            AccountEditor(kind: kind, accounts: snapshot.accounts)
        case .settings(let id):
            if let card = credit(id) {
                AccountEditor(kind: card.kind, accounts: snapshot.accounts, credit: card)
            } else if let account = snapshot.accounts.first(where: { $0.id == id }) {
                AccountEditor(kind: account.kind, accounts: snapshot.accounts, cash: account)
            }
        case .record(let initialID, let draft):
            QuickEntrySheet(snapshot: snapshot, initialAccountID: initialID, spoken: draft)
        case .editEntry(let entry, let fullEdit):
            QuickEntrySheet(snapshot: snapshot, editing: entry, fullEdit: fullEdit)
        case .close(let id):
            if let card = credit(id) { StatementEditor(card: card, entries: snapshot.entries) }
        case .repay(let id, let statementID):
            if let card = credit(id), let bill = card.statements.first(where: { $0.id == statementID }) {
                RepaymentEditor(card: card, bill: bill, accounts: snapshot.accounts)
            }
        case .newFinancing(let cardID, let statementID):
            FinancingEditor(snapshot: snapshot, cardID: cardID, statementID: statementID)
        case .detail(let original):
            let entry = snapshot.entries.first { $0.id == original.id } ?? original
            let sources = snapshot.imports.linked[entry.id] ?? []
            EntryDetail(
                entry: entry, hidden: hidden, sources: sources, snapshot: snapshot,
                onOpenSavings: { id in
                    route = nil
                    planSegment = .savings
                    planPath = id.map { [.savingsGoal($0)] } ?? []
                    selectedTab = .plan
                },
                onEdit: { full in
                    route = .editEntry(entry, full)
                }
            )
        }
    }

    private func credit(_ id: String) -> CreditAccount? {
        snapshot.creditAccounts.first { $0.id == id }
    }
}

/// Do not construct prefilled editors until the user explicitly reveals ledger amounts.
struct AmountVisibilityGate<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("maskAmounts") private var hidden = false
    var required = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        if required && hidden {
            ContentUnavailableView {
                Label("金额已隐藏", systemImage: "eye.slash")
            } description: {
                Text("继续后，整个账本的金额都会显示。")
            } actions: {
                Button("显示金额并继续") { hidden = false }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("privacy.reveal")
                Button("取消", role: .cancel) { dismiss() }
                    .accessibilityIdentifier("privacy.cancel")
            }
        } else {
            content()
        }
    }
}
