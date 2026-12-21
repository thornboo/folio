import SwiftUI

struct PaymentNoticeEntry: View {
    let inbox: PaymentNoticeInbox
    let open: () -> Void

    private var detail: String {
        if inbox.failed { return "无法读取，请检查接收设置" }
        if inbox.overflow { return "有通知未能保存，请补查正式账单" }
        if inbox.matching { return "正在核对账户和流水" }
        if inbox.postingFailed { return "自动处理暂停，请核对最新记录" }
        if inbox.pending > 0 { return "\(inbox.pending) 笔待核对" }
        if inbox.rows.contains(where: \.inStatementReview) { return "同单已列入待确认流水" }
        let waiting = inbox.rows.count(where: \.awaitingStatement)
        if waiting > 0 { return "\(waiting) 笔已入账，待正式账单核销" }
        if !inbox.rows.isEmpty, inbox.rows.allSatisfy(\.reversed) { return "通知入账已撤销" }
        return inbox.rows.isEmpty ? "查看通知和已允许的来源" : "已与账本核对"
    }

    var body: some View {
        Button(action: open) {
            FolioCard(padding: 16) {
                HStack(spacing: 12) {
                    FolioIconBadge(symbol: "bell.badge", color: FolioTheme.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("支付通知").font(.headline)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
            }
        }.buttonStyle(.plain).privacySensitive().accessibilityIdentifier("imports.notices")
    }
}

struct PaymentNoticeInboxView: View {
    private struct Request: Identifiable {
        enum Action {
            case remove, confirm
            case undo(String)
        }
        let id = UUID()
        let scope: RuleScope
        let ids: Set<UUID>
        let action: Action
    }

    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var request: Request?
    @State private var reconcile = false
    @State private var failed = false
    private var inbox: PaymentNoticeInbox { ledger.paymentInbox }

    var body: some View {
        List {
            if inbox.failed {
                Section {
                    Label("未能读取通知，请检查接收设置。", systemImage: "exclamationmark.triangle")
                }
            } else {
                if inbox.postingFailed {
                    Section {
                        Text("未能完成自动处理。请核对账本，重试时会重新查重。")
                        Button("重新核对") {
                            ledger.refreshPaymentInbox()
                            ledger.inbox.refresh()
                        }.disabled(ledger.saving)
                    }.listRowBackground(FolioTheme.card)
                }
                if inbox.overflow {
                    Section {
                        Text("收件箱曾达到上限，部分新通知未保存。请核对正式账单并移除已处理的通知。")
                        Button("知道了") {
                            guard let binding = ledger.modelBinding else { return }
                            do {
                                try ledger.acknowledgeMissedNotices(binding: binding)
                            } catch { failed = true }
                        }.disabled(ledger.saving)
                    }
                    .listRowBackground(FolioTheme.card)
                }
                if inbox.matching {
                    ProgressView("正在核对账户和流水")
                } else if inbox.rows.isEmpty {
                    ContentUnavailableView(
                        "暂无支付通知", systemImage: "bell",
                        description: Text("授权来源并设置通知自动化后，可识别的支付提醒会出现在这里。")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    group("待核对", rows: inbox.rows.filter(\.needsReview))
                    group("已列入待确认流水", rows: inbox.rows.filter(\.inStatementReview))
                    group("已入账，待正式账单核销", rows: inbox.rows.filter(\.awaitingStatement))
                    group("正式账单已核销", rows: inbox.rows.filter { !$0.settledBy.isEmpty })
                    group("账本已有记录", rows: inbox.rows.filter { $0.recorded && $0.noticeBatchID == nil })
                    group("已撤销", rows: inbox.rows.filter(\.reversed))
                }
            }

            Section {
                Button {
                    reconcile = true
                } label: {
                    Label("导入正式账单核对", systemImage: "arrow.triangle.2.circlepath")
                }.disabled(ledger.saving)
                NavigationLink {
                    PaymentNoticeSettings()
                } label: {
                    Label("接收设置", systemImage: "slider.horizontal.3")
                }
            } footer: {
                Text("同笔消费只记一次，导入正式账单后自动核对。收件箱最多保存 64 条通知，超过 30 天后清理。移除通知不影响交易和核销记录。")
            }
            .listRowBackground(FolioTheme.card)
        }
        .privacySensitive()
        .scrollContentBackground(.hidden)
        .background(FolioTheme.canvas.ignoresSafeArea())
        .navigationTitle("支付通知")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }.accessibilityIdentifier("notices.done")
            }
        }
        .sheet(isPresented: $reconcile) {
            AmountVisibilityGate { ReconciliationView() }
        }
        .onChange(of: phase) { if phase != .active { request = nil } }
        .alert(item: $request, content: confirmation)
        .alert("通知已更新，请重新核对", isPresented: $failed) {
            Button("好") { ledger.refreshPaymentInbox() }
        } message: {
            Text("如有已关联或修改的交易，请到导入记录核对后再撤销。")
        }
    }

    private func ask(_ action: Request.Action, for row: PaymentNoticeInbox.Row) {
        do {
            request = Request(scope: try ledger.currentRuleScope(), ids: row.ids, action: action)
        } catch { failed = true }
    }

    private func confirmation(_ item: Request) -> Alert {
        guard let row = inbox.rows.first(where: { $0.ids == item.ids }), phase == .active else {
            return Alert(title: Text("通知已更新，请重新核对"))
        }
        let title: String
        let detail: String
        let button: Alert.Button
        let payment = [row.payment.merchant, Yuan.format(row.payment.amountFen), row.account]
            .compactMap { $0 }.joined(separator: " · ")
        switch item.action {
        case .remove:
            title = "移除这 \(item.ids.count) 条通知？"
            detail = "只移除收件箱内的通知，账本中的交易和余额不变。"
            button = .destructive(Text("移除")) { apply(item) }
        case .confirm:
            title = "确认这笔支出？"
            detail = "\(payment)\n请与支付记录核实。确认后只记一笔，该商户将计入已确认商户。"
            button = .default(Text("确认入账")) { apply(item) }
        case .undo:
            title = "撤销这笔通知入账？"
            detail = "\(payment)\n将冲销这笔支出，同一通知不会再次自动入账。" + (row.automatic ? "已用额度不退回。" : "")
            button = .destructive(Text("确认撤销")) { apply(item) }
        }
        return Alert(
            title: Text(title), message: Text(detail), primaryButton: button, secondaryButton: .cancel(Text("取消")))
    }

    private func apply(_ item: Request) {
        Task {
            do {
                guard try ledger.currentRuleScope() == item.scope,
                    let row = inbox.rows.first(where: { $0.ids == item.ids })
                else { throw ImportError.stale }
                switch item.action {
                case .remove:
                    try ledger.removePaymentNotices(item.ids, binding: item.scope.binding)
                case .confirm:
                    guard row.canConfirm else { throw ImportError.stale }
                    try await ledger.confirmPaymentNotices(item.ids, scope: item.scope)
                case .undo(let batch):
                    guard row.noticeBatchID == batch, row.awaitingStatement else { throw ImportError.stale }
                    try await ledger.save { try await $0.undoImport(batch, expectedRetained: []) }
                }
            } catch { failed = true }
        }
    }

    @ViewBuilder private func group(_ title: String, rows: [PaymentNoticeInbox.Row]) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 7) {
                        PaymentNoticeDetail(row: row)
                        status(row).font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 18) {
                            if row.canConfirm {
                                Button("核对入账") { ask(.confirm, for: row) }
                                    .accessibilityIdentifier("notices.confirm")
                            } else if row.awaitingStatement, let batch = row.noticeBatchID {
                                Button("撤销入账") { ask(.undo(batch), for: row) }
                                    .accessibilityIdentifier("notices.undo")
                            }
                            Spacer()
                            Button("移除通知", role: .destructive) { ask(.remove, for: row) }
                                .accessibilityIdentifier("notices.remove")
                        }
                        .buttonStyle(.borderless).font(.subheadline).disabled(ledger.saving)
                    }
                    .padding(.vertical, 5)
                }
            } header: {
                Text("\(title) · \(rows.count) 笔")
            }
            .listRowBackground(FolioTheme.card)
        }
    }

    @ViewBuilder private func status(_ row: PaymentNoticeInbox.Row) -> some View {
        if row.inStatementReview {
            Label("请回到账单收件箱核对同单流水", systemImage: "link")
        } else if !row.settledBy.isEmpty {
            Label(row.settledBy.map(\.name).joined(separator: "、") + "账单已关联，未重复扣款", systemImage: "checkmark.circle")
        } else if row.awaitingStatement {
            Label(row.automatic ? "双来源核对一致 · 自动入账" : "已手动确认入账", systemImage: "checkmark.circle")
        } else if case .review(let reason) = row.decision, reason != .manual {
            Text(reason == .uncertainDate ? "缺少交易时间" : reason.title)
        } else if row.ids.count > 1 {
            Label("\(row.ids.count) 条通知合并显示", systemImage: "link")
        }
    }
}

private struct PaymentNoticeDetail: View {
    let row: PaymentNoticeInbox.Row

    var body: some View {
        let payment = row.payment
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(payment.merchant ?? payment.event.name)
                Spacer()
                Text(Yuan.format(payment.amountFen)).monospacedDigit().layoutPriority(1)
            }.font(.headline)
            Text(row.origins.map(\.rawValue).joined(separator: " · "))
            Text(
                [payment.event.name, payment.category, row.account ?? payment.funding?.label]
                    .compactMap { $0 }.joined(separator: " · "))
            HStack(spacing: 4) {
                Text(payment.occurredAt == nil ? "送达" : "交易")
                Text((payment.occurredAt ?? payment.receivedAt).formatted(date: .abbreviated, time: .standard))
            }.foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notices.detail")
    }
}

extension NoticeFunding {
    fileprivate var label: String {
        switch self {
        case .card(let issuer, let tail, _): "\(issuer) 尾号 \(tail)"
        case .alipayBalance: "支付宝余额"
        case .wechatBalance: "微信零钱"
        case .huabei: "花呗"
        case .yuebao: "余额宝"
        }
    }
}
