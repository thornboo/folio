import AppIntents
import SwiftUI

struct ShortcutSettingsView: View {
    let snapshot: LedgerSnapshot
    @Environment(LedgerSession.self) private var ledger
    @AppStorage(LedgerSession.spokenFundsKey) private var spokenBinding = ""
    @State private var binding: UUID?
    @State private var policy: PostingPolicy?
    @State private var confirming = false
    @State private var failed = false

    var body: some View {
        List {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("“用 folio 记录支出”")
                        Text("等 Siri 询问，再说“支付宝买咖啡 19.9 元”。核对扣款账户后点保存。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "mic")
                }
                Label("“问 folio 还能花多少”", systemImage: "wallet.bifold")
                Toggle("允许 Siri 读出可支配金额", isOn: speak)
                    .disabled(binding == nil && spokenBinding.isEmpty)
                    .accessibilityIdentifier("shortcuts.speak")
            } header: {
                Text("试着对 Siri 说")
            } footer: {
                Text("默认只打开总览。开启后，Siri 可以在解锁时显示或读出金额。隐藏金额时不朗读。")
            }
            .listRowBackground(FolioTheme.card)

            Section {
                NavigationLink {
                    AmountVisibilityGate { PaymentNoticeSettings() }
                } label: {
                    HStack {
                        Label("支付通知", systemImage: "bell.badge")
                        Spacer()
                        let inbox = ledger.paymentInbox
                        Text(inbox.failed ? "需检查" : inbox.sources.isEmpty ? "未开启" : "已允许 \(inbox.sources.count) 个来源")
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("shortcuts.notices")
            } footer: {
                Text("iOS 27 通知自动化。按 App 允许接收，自动入账需要单独授权。")
            }
            .listRowBackground(FolioTheme.card)

            Section {
                Toggle("沿用自动入账规则", isOn: posting)
                    .disabled(policy == nil || (ledger.saving && policy?.shortcutGrant == nil))
                    .accessibilityIdentifier("shortcuts.posting")
                NavigationLink {
                    PostingRulesView()
                } label: {
                    Label("管理自动入账规则", systemImage: "checklist")
                }
            } header: {
                Text("快捷指令送来的图片和表格")
            } footer: {
                Text("默认在本机识别、查重，等你核对。开启后只处理新送来的图片和表格，不包含支付通知。")
            }
            .listRowBackground(FolioTheme.card)

            Section {
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("截屏 → 存到 folio 收件箱")
                        Text("新建快捷指令，依次添加这两个操作。再到 iPhone「设置 → 操作按钮」中选用它。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "rectangle.dashed.badge.record")
                }
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
            } header: {
                Text("用操作按钮收账单")
            } footer: {
                Text("批量导入时，把「截屏」换成「选择照片」或「选择文件」，并开启多选。")
            }
            .listRowBackground(FolioTheme.card)
        }
        .scrollContentBackground(.hidden)
        .background(FolioTheme.canvas.ignoresSafeArea())
        .navigationTitle("Siri 与快捷指令")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .onChange(of: snapshot.revision) { refresh() }
        .onChange(of: ledger.saving) { if !ledger.saving { refresh() } }
        .alert("允许快捷指令自动入账？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认允许") { setPosting(true) }
        } message: {
            Text("任何快捷指令都能送入图片和表格。只有符合平台、账户、商户和限额等规则的支出才会自动入账。")
        }
        .alert("无法更新授权", isPresented: $failed) {
            Button("重试") { refresh() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请确认账本已解锁、设备时间正确，再核对开关状态。")
        }
    }

    private var speak: Binding<Bool> {
        Binding(
            get: { !spokenBinding.isEmpty && (binding == nil || binding?.uuidString == spokenBinding) },
            set: { enabled in
                spokenBinding = enabled ? (binding?.uuidString ?? "") : ""
            }
        )
    }

    private var posting: Binding<Bool> {
        Binding(
            get: { policy?.shortcutGrant != nil },
            set: { enabled in
                if enabled { confirming = true } else { setPosting(false) }
            }
        )
    }

    private func refresh() {
        guard !ledger.saving else { return }
        do {
            let workspace = try ledger.reviewWorkspace(for: snapshot.revision)
            // The user can still revoke speech if the independent posting file is unreadable.
            binding = workspace.binding
            policy = try PostingPolicy.read(in: workspace)
        } catch {
            policy = nil
            failed = true
        }
    }

    private func setPosting(_ enabled: Bool) {
        guard let policy else { return }
        do {
            try ledger.setShortcutPosting(enabled, binding: policy.binding)
            self.policy = try PostingPolicy.read(in: ledger.postingWorkspaceToStop(binding: policy.binding))
        } catch {
            failed = true
        }
    }
}
