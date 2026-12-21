import AppIntents
import UniformTypeIdentifiers

// Keep the authentication and foreground declarations on each concrete intent.
// Xcode's metadata extractor does not inherit these from protocol extensions.
struct QuickEntryIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static let title: LocalizedStringResource = "快速记账"
    static let description = IntentDescription("打开 folio 记账页，适合绑定操作按钮。")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await LedgerSession.live.openShortcut(.entry(nil))
        return .result()
    }
}

struct SpokenExpenseIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static let title: LocalizedStringResource = "说一笔支出"
    static let description = IntentDescription("用一句话预填支出，在 folio 核对后保存。")

    @Parameter(title: "消费内容", requestValueDialog: "这笔支出花了多少钱？比如，午餐 28 元。")
    var expense: String

    static var parameterSummary: some ParameterSummary {
        Summary("预填支出 \(\.$expense)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let draft = SpokenExpense(expense) else { throw ShortcutFailure.unclear }
        try await LedgerSession.live.openShortcut(.entry(draft))
        return .result(dialog: "请在 folio 核对扣款账户并保存。")
    }
}

struct OpenInboxIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static let title: LocalizedStringResource = "打开账单收件箱"

    @MainActor
    func perform() async throws -> some IntentResult {
        try await LedgerSession.live.openShortcut(.inbox)
        return .result()
    }
}

struct ReceiveBillsIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static let title: LocalizedStringResource = "存到 folio 收件箱"
    static let description = IntentDescription("接收截图、CSV、TSV、XLSX 或 ZIP，在本机识别和查重。ZIP 原件需在 folio 中打开核对。")

    @Parameter(
        title: "截图或账单", supportedContentTypes: [.image, .commaSeparatedText, .tabSeparatedText, .spreadsheet, .zip],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("将 \(\.$files) 存到 folio 收件箱")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await LedgerSession.live.receiveShortcut(files)
        return .result()
    }
}

struct AvailableFundsIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    static let title: LocalizedStringResource = "查看还能花多少"
    static let description = IntentDescription("查看扣除待付和预留后的可支配金额。默认不朗读金额。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ledger = LedgerSession.live
        try await ledger.openShortcut(.overview)
        if let answer = try await ledger.shortcutFunds() {
            return .result(dialog: "\(answer)")
        }
        return .result(dialog: "请在 folio 总览查看可支配金额。")
    }
}

struct FolioShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QuickEntryIntent(),
            phrases: ["Log a transaction in \(.applicationName)", "Open quick entry in \(.applicationName)"],
            shortTitle: "快速记账", systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: SpokenExpenseIntent(),
            phrases: ["Record an expense with \(.applicationName)", "Dictate an expense to \(.applicationName)"],
            shortTitle: "说一笔支出", systemImageName: "mic"
        )
        AppShortcut(
            intent: OpenInboxIntent(),
            phrases: ["Open my \(.applicationName) inbox", "Review bills in \(.applicationName)"],
            shortTitle: "账单收件箱", systemImageName: "tray.full"
        )
        AppShortcut(
            intent: AvailableFundsIntent(),
            phrases: ["Ask \(.applicationName) how much I can spend", "Check available funds in \(.applicationName)"],
            shortTitle: "还能花多少", systemImageName: "wallet.bifold"
        )
    }
}
