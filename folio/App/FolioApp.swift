import SwiftUI

@main
struct FolioApp: App {
    @UIApplicationDelegateAdaptor(MailRefreshDelegate.self) private var mailDelegate
    @State private var session = LedgerSession.live
    @State private var restored = false
    @AppStorage("appearanceMode") private var appearanceRaw = AppAppearance.system.rawValue
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if session.appLock.isLocked {
                    AppLockView()
                } else {
                    switch session.state {
                    case .loading:
                        ProgressView("正在打开账本")
                    case .locked:
                        ContentUnavailableView("账本已锁定", systemImage: "lock", description: Text("请解锁设备后再试。"))
                    case .unavailable(let message):
                        NavigationStack {
                            ContentUnavailableView {
                                Label("无法打开本地账本", systemImage: "externaldrive.badge.exclamationmark")
                            } description: {
                                Text(message)
                            } actions: {
                                Button("重试") { Task { await session.load() } }
                                    .buttonStyle(.borderedProminent)
                                if session.canRecover {
                                    NavigationLink("从备份恢复") { BackupCenter(snapshot: nil) }
                                        .accessibilityIdentifier("recovery.open")
                                }
                            }
                        }
                    case .ready(let snapshot):
                        ContentView(snapshot: snapshot)
                            .id(session.ledgerIdentity)
                    }
                }
            }
            .onChange(of: session.ledgerIdentity) { restored = true }
            .alert("账本已恢复", isPresented: $restored) {
                Button("好", role: .cancel) {}
            } message: {
                Text("已重新载入账户、交易、资金计划和心愿单。")
            }
            .tint(FolioTheme.accent)
            .preferredColorScheme((AppAppearance(rawValue: appearanceRaw) ?? .system).colorScheme)
            .environment(session)
            .defaultAppStorage(session.preferences)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .task {
                #if DEBUG
                    // Seed only an isolated UI test ledger. The simulator has no Siri dictation.
                    if session.isolatedFixture != nil,
                        let sample = ProcessInfo.processInfo.environment["FOLIO_TEST_SPOKEN_EXPENSE"]
                    {
                        let intent = SpokenExpenseIntent()
                        intent.expense = sample
                        _ = try? await intent.perform()
                        return
                    }
                    let env = ProcessInfo.processInfo.environment
                    if session.isolatedFixture != nil, let sample = env["FOLIO_TEST_PAYMENT_NOTICES"],
                        sample == "paired" || sample == "next"
                    {
                        await deliverTestNotices(
                            time: env["FOLIO_TEST_NOTICE_DATE"] ?? BusinessDay.local(.now) + " 00:00:00",
                            next: sample == "next")
                    }
                #endif
                await session.load()
            }
            .onChange(of: phase) {
                if phase == .active {
                    Task { await session.load() }
                } else {
                    session.mailSync.cancel()
                    if phase == .background {
                        restored = false
                        session.enterBackground()
                        session.inbox.clear()
                        session.paymentInbox.clear()
                    }
                    session.finances.clear()
                    session.invalidateRules()
                    session.models.clear()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            ) { _ in
                session.lock()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            ) { _ in
                Task { await session.load() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) {
                _ in
                Task { await session.load() }
            }
        }
    }

    #if DEBUG
        private func deliverTestNotices(time: String, next: Bool) async {
            let order = next ? "9002" : "9001"
            let amount = next ? "12.50" : "16.80"
            let wallet = "支付成功，金额：\(amount)元，商户：云朵咖啡，支付方式：招行储蓄卡(1234)，交易时间：\(time)，交易单号：PAY-\(order)"
            let bank = "您尾号1234的储蓄卡于\(time)通过支付宝消费人民币\(amount)元，商户：云朵咖啡，余额9,876.54元，银行流水号：BANK-\(order)"
            for source in [PaymentNoticeOrigin.alipay, .alipay, .cmb] {
                let intent = ReceivePaymentNoticeIntent()
                intent.origin = source
                intent.appName = source.rawValue
                intent.noticeTitle = "交易提醒"
                intent.subtitle = nil
                intent.body = source == .cmb ? bank : wallet
                intent.deliveredAt = .now
                _ = try? await intent.perform()
            }
        }
    #endif
}
