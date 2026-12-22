import SwiftUI

struct PaymentNoticeSettings: View {
    private struct Change: Identifiable {
        let id = UUID()
        let binding: UUID
        let source: PaymentNoticeOrigin?
        let enabling: Bool
    }

    @Environment(LedgerSession.self) private var ledger
    @State private var change: Change?
    @State private var failed = false
    private var inbox: PaymentNoticeInbox { ledger.paymentInbox }

    var body: some View {
        List {
            Section {
                if inbox.availability != .manualOnly {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("1. 在下方允许一个来源，再打开「快捷指令 → 自动化」，选择收到指定 App 的通知。")
                            Text("2. 选同一个 App，筛选扣款或支付成功提醒。微信请限定标题为「微信支付」，避免传入聊天消息。")
                            Text("3. 添加「提交支付通知到 folio」，选定来源。将 App 名称、标题、正文和日期分别绑定到通知变量，副标题可选。")
                            Text("4. 如果系统允许，选择立即运行。请勿把正文或日期写成固定文字。")
                        }.font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 6)
                    } label: {
                        Label("如何设置通知自动化", systemImage: "bolt.badge.clock")
                    }
                }
                NavigationLink {
                    PostingRulesView(defaultInput: .notices)
                } label: {
                    Label("通知自动入账规则", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("notices.rules")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(inbox.availability.guidance).accessibilityIdentifier("notices.availability")
                    Text("自动入账需单独授权。打开 folio 时，支付平台和银行通知一致且符合规则才会记账。")
                    if ledger.appLock.enabled {
                        Text("应用锁开启时，切到后台会暂停接收。解锁后可导入正式账单补漏。")
                    }
                }
            }
            .listRowBackground(FolioTheme.card)

            if inbox.failed {
                Section {
                    Button("重新读取") { ledger.refreshPaymentInbox() }
                    Button("重置通知收件箱", role: .destructive) {
                        if let binding = ledger.modelBinding {
                            change = Change(binding: binding, source: nil, enabling: false)
                        }
                    }
                } header: {
                    Text("无法读取接收设置")
                } footer: {
                    Text("重置会关闭全部通知来源，移除支付通知。账本和其他收件箱内容不受影响。")
                }
                .listRowBackground(FolioTheme.card)
            } else {
                Section {
                    ForEach(PaymentNoticeOrigin.allCases.filter { $0.provider != .bank }, id: \.self) { source in
                        toggle(source)
                    }
                } header: {
                    Text("支付 App")
                } footer: {
                    Text("关闭来源时会移除它的通知。其他来源和已入账的交易不受影响。")
                }
                .listRowBackground(FolioTheme.card)

                Section {
                    ForEach(PaymentNoticeOrigin.allCases.filter { $0.provider == .bank }, id: \.self) { source in
                        toggle(source)
                    }
                } header: {
                    Text("银行 App")
                } footer: {
                    Text("每家银行分别授权。只在本机保留核对所需字段，不保存通知原文。隐藏金额或受保护数据不可用时跳过接收。")
                }
                .listRowBackground(FolioTheme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(FolioTheme.canvas.ignoresSafeArea())
        .navigationTitle("支付通知")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { ledger.refreshPaymentInbox() }
        .alert(item: $change) { request in
            let name = request.source?.rawValue ?? "全部来源"
            let title = request.enabling ? "允许接收\(name)通知？" : "关闭\(name)并移除通知？"
            let detail =
                request.enabling
                ? "只允许接收这个来源。快捷指令传入的内容可能不准确，请谨慎设置自动入账规则。收件箱中的通知最多保留 30 天。"
                : "此操作会清除对应的通知和授权，不会删除正式交易。"
            return Alert(
                title: Text(title), message: Text(detail),
                primaryButton: request.enabling
                    ? .default(Text("允许接收")) { apply(request) }
                    : .destructive(Text("关闭并移除")) { apply(request) },
                secondaryButton: .cancel(Text("取消")))
        }
        .alert("未能更新通知设置", isPresented: $failed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请确认设备已解锁，检查本机存储空间后重试。")
        }
    }

    private func toggle(_ source: PaymentNoticeOrigin) -> some View {
        Toggle(
            source.rawValue,
            isOn: Binding(
                get: { inbox.sources.contains(source) },
                set: { enabled in
                    guard let binding = ledger.modelBinding else { return }
                    change = Change(binding: binding, source: source, enabling: enabled)
                })
        )
        .disabled(ledger.modelBinding == nil)
        .accessibilityIdentifier("notices.allow.\(source.rawValue)")
    }

    private func apply(_ request: Change) {
        do {
            if let source = request.source {
                try ledger.setNoticeSource(source, enabled: request.enabling, binding: request.binding)
            } else {
                try ledger.resetPaymentNotices(binding: request.binding)
            }
        } catch {
            ledger.refreshPaymentInbox()
            failed = true
        }
    }
}
