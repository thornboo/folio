import SwiftUI

@main
struct FolioApp: App {
    @State private var session = LedgerSession()
    @State private var restored = false
    @AppStorage("appearanceMode") private var appearanceRaw = AppAppearance.system.rawValue
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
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
            .task { await session.load() }
            .onChange(of: phase) {
                if phase == .active {
                    Task { await session.load() }
                } else {
                    if phase == .background { session.inbox.clear() }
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
}
