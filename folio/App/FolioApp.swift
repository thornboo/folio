import SwiftUI

@main
struct FolioApp: App {
    @State private var session = LedgerSession()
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
                    ContentUnavailableView {
                        Label("无法打开本地账本", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试") { Task { await session.load() } }
                            .buttonStyle(.borderedProminent)
                    }
                case .ready(let snapshot):
                    ContentView(snapshot: snapshot)
                }
            }
            .environment(session)
            .defaultAppStorage(session.preferences)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .task { await session.load() }
            .onChange(of: phase) {
                if phase == .active { Task { await session.load() } }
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
