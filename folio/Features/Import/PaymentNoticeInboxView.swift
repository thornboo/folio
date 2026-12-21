import SwiftUI

struct PaymentNoticeEntry: View {
    let inbox: PaymentNoticeInbox
    let open: () -> Void

    private var detail: String {
        if inbox.failed { return "无法读取，请检查接收设置" }
        if inbox.overflow { return "有通知未能保存，请补查正式账单" }
        if inbox.matching { return "正在核对账户和流水" }
        if inbox.pending > 0 { return "\(inbox.pending) 笔待核对 · 未扣减余额" }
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
    private struct Removal: Identifiable {
        let id = UUID()
        let binding: UUID
        let ids: Set<UUID>
    }

    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var removal: Removal?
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
                    group("待核对", rows: inbox.rows.filter { !$0.recorded })
                    group("账本已有记录", rows: inbox.rows.filter(\.recorded))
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
                Text("通知只供核对，不会自动入账。匹配到同一笔消费的多条通知会一起显示。最多保存 64 条，超过 30 天后在下次读取时清理。")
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
        .alert(item: $removal) { request in
            Alert(
                title: Text("移除这 \(request.ids.count) 条通知？"),
                message: Text("只移除收件箱内的通知，账本中的交易和余额不变。"),
                primaryButton: .destructive(Text("移除")) {
                    do {
                        try ledger.removePaymentNotices(request.ids, binding: request.binding)
                    } catch { failed = true }
                },
                secondaryButton: .cancel(Text("取消")))
        }
        .alert("通知已更新，请重新核对", isPresented: $failed) {
            Button("好") { ledger.refreshPaymentInbox() }
        }
    }

    @ViewBuilder private func group(_ title: String, rows: [PaymentNoticeInbox.Row]) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 7) {
                        PaymentNoticeDetail(row: row)
                        HStack {
                            if case .review(let reason) = row.decision, reason != .manual {
                                Text(reason == .uncertainDate ? "缺少交易时间" : reason.title)
                                    .foregroundStyle(.secondary)
                            } else if row.ids.count > 1 {
                                Label("\(row.ids.count) 条通知合并显示", systemImage: "link")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除通知", role: .destructive) {
                                if let binding = ledger.modelBinding {
                                    removal = Removal(binding: binding, ids: row.ids)
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(ledger.saving)
                            .accessibilityIdentifier("notices.remove")
                        }.font(.subheadline)
                    }
                    .padding(.vertical, 5)
                }
            } header: {
                Text("\(title) · \(rows.count) 笔")
            }
            .listRowBackground(FolioTheme.card)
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
