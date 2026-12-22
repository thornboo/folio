import SwiftUI

struct AppLockView: View {
    @Environment(LedgerSession.self) private var session

    var body: some View {
        let lock = session.appLock
        ContentUnavailableView {
            Label("账本已锁定", systemImage: "lock.fill")
        } description: {
            Text(lock.message ?? "验证身份后继续使用 folio。")
        } actions: {
            Button("解锁账本") {
                Task { await session.unlockApp() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(lock.verifying)
            .accessibilityIdentifier("lock.unlock")
        }
        .background(FolioTheme.canvas.ignoresSafeArea())
    }
}

struct AppLockSettings: View {
    @Environment(LedgerSession.self) private var session

    var body: some View {
        let lock = session.appLock
        Form {
            Section {
                Toggle(
                    isOn: Binding(
                        get: { lock.enabled },
                        set: { enabled in
                            Task { await lock.setEnabled(enabled) }
                        })
                ) {
                    Label("应用锁", systemImage: "lock.shield")
                }
                .disabled(lock.verifying || session.saving)
                .accessibilityIdentifier("lock.toggle")
                if let message = lock.message {
                    Text(message).foregroundStyle(.secondary)
                }
            } footer: {
                Text("开启后，每次启动或从后台返回都需要通过面容 ID、触控 ID 或设备密码验证。关闭应用锁也需要验证。")
            }
            Section("锁定期间") {
                Text("暂停接收支付通知、邮箱同步、快捷指令和自动入账。锁定时错过的通知可能需要用正式账单补录。")
                Text("从分享菜单传入的文件会留在受保护的收件箱，解锁后再处理。")
            }
            if lock.enabled {
                Button("立即锁定") { session.lock() }
                    .disabled(session.saving || lock.verifying)
                    .accessibilityIdentifier("lock.now")
            }
        }
        .navigationTitle("应用锁")
        .navigationBarTitleDisplayMode(.inline)
    }
}
