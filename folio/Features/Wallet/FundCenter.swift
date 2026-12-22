import SwiftUI

extension FundItem {
    fileprivate var displayAmount: String {
        if isOpen { return Yuan.format(remainingFen) }
        return Yuan.format(settledFen > 0 ? settledFen : amountFen)
    }
}

struct FundCenterLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool
    var accountID: String?

    var body: some View {
        NavigationLink(value: LedgerDestination.funds(accountID)) {
            FolioLedgerLine(symbol: "clock.arrow.circlepath", tint: FolioTheme.accent, disclosure: true) {
                Text("资金跟踪").font(FolioFont.headline)
                if accountID == nil {
                    Text("冻结、押金、待结算与退款").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            } value: {
                if !hidden {
                    let active = snapshot.fundItems.filter {
                        $0.isOpen && (accountID == nil || $0.accountID == accountID)
                    }
                    let late = active.count { $0.isOverdue(on: snapshot.plan.window.today) }
                    if late > 0 {
                        Text("\(late) 笔已超期").font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
                    } else if !active.isEmpty {
                        Text("\(active.count) 笔跟踪中").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accountID == nil ? "wallet.funds" : "account.funds")
    }
}

struct FundCenter: View {
    let snapshot: LedgerSnapshot
    let accountID: String?
    let openEntry: (LedgerEntry) -> Void
    @Environment(LedgerSession.self) private var session
    @State private var adding = false

    var body: some View {
        let accounts = Dictionary(uniqueKeysWithValues: snapshot.balanceAccounts.map { ($0.id, $0.name) })
        let items = snapshot.fundItems.filter { accountID == nil || $0.accountID == accountID }
        let active = items.filter(\.isOpen).sorted {
            if $0.expectedOn == $1.expectedOn { return $0.startedAt > $1.startedAt }
            return ($0.expectedOn ?? "9999-12-31") < ($1.expectedOn ?? "9999-12-31")
        }
        let history = items.filter { !$0.isOpen }.sorted { $0.startedAt > $1.startedAt }
        List {
            Section {
                if let accountID, let name = accounts[accountID] { LabeledContent("当前账户", value: name) }
                Button {
                    adding = true
                } label: {
                    Label("新增跟踪", systemImage: "plus")
                }
                .disabled(session.saving)
                .accessibilityIdentifier("fund.add")
            } footer: {
                Text("要跟踪退款，请在账单中打开原消费，选择「跟踪退款」。")
            }
            if items.isEmpty {
                ContentUnavailableView("暂无跟踪记录", systemImage: "clock.arrow.circlepath")
            }
            rows("跟踪中", items: active, accounts: accounts)
            rows("已结束", items: history, accounts: accounts)
        }
        .privacySensitive()
        .navigationTitle("资金跟踪")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            AmountVisibilityGate { FundEditor(snapshot: snapshot, accountID: accountID) }
        }
    }

    @ViewBuilder private func rows(_ title: String, items: [FundItem], accounts: [String: String]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    NavigationLink {
                        AmountVisibilityGate { FundDetail(id: item.id, openEntry: openEntry) }
                    } label: {
                        let late = item.isOverdue(on: snapshot.plan.window.today)
                        FolioLedgerLine(
                            symbol: late ? "exclamationmark.circle" : (item.isOpen ? "clock" : "checkmark.circle"),
                            tint: late ? FolioTheme.warning : FolioTheme.accent
                        ) {
                            Text(item.merchant).font(FolioFont.headline)
                            Text("\(item.kind.title) · \(accounts[item.accountID] ?? "原账户")")
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            if item.isOpen, let day = item.expectedOn {
                                Text(late ? "已超过预计日 \(day)" : "预计 \(day)")
                                    .font(FolioFont.caption)
                                    .foregroundStyle(late ? FolioTheme.warning : FolioTheme.secondaryText)
                            }
                        } value: {
                            FolioLedgerAmount(item.displayAmount).font(FolioFont.amount)
                            Text(item.statusTitle).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("fund.item")
                }
            }
        }
    }
}

struct FundRefundSection: View {
    let snapshot: LedgerSnapshot
    let purchase: LedgerEntry
    @Environment(LedgerSession.self) private var session
    @State private var tracking = false

    var body: some View {
        let refunds = snapshot.fundItems.filter { $0.expenseID == purchase.id && $0.kind == .refund }
        let canTrack = purchase.refundedFen < purchase.amountFen && !refunds.contains(where: \.isOpen)
        if canTrack || !refunds.isEmpty {
            FolioCard {
                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                    ForEach(refunds) { item in
                        NavigationLink {
                            AmountVisibilityGate { FundDetail(id: item.id, openEntry: nil) }
                        } label: {
                            HStack {
                                Text("退款 · \(item.statusTitle)")
                                Spacer()
                                FolioLedgerAmount(item.displayAmount)
                                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                            }
                            .frame(minHeight: FolioLayout.minHit)
                        }
                        .accessibilityIdentifier("detail.refundStatus")
                    }
                    if canTrack {
                        Button {
                            tracking = true
                        } label: {
                            Label("跟踪退款", systemImage: "clock.arrow.circlepath").font(FolioFont.headline)
                        }
                        .disabled(session.saving)
                        .accessibilityIdentifier("detail.trackRefund")
                        Text("已申请但还没到账的退款，等到账后再冲减原消费。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
            }
            .privacySensitive()
            .sheet(isPresented: $tracking) {
                AmountVisibilityGate {
                    FundEditor(snapshot: snapshot, accountID: purchase.draft.accountID, purchase: purchase)
                }
            }
        }
    }
}

private struct FundDetail: View {
    let id: String
    let openEntry: ((LedgerEntry) -> Void)?
    @Environment(LedgerSession.self) private var session
    @State private var operation: Operation?

    private struct Operation: Identifiable {
        let id = UUID()
        let item: FundItem
        let action: FundAction
    }

    var body: some View {
        if case .ready(let snapshot) = session.state, let item = snapshot.fundItems.first(where: { $0.id == id }) {
            List {
                Section {
                    LabeledContent("商户或事项", value: item.merchant)
                    let account = snapshot.balanceAccounts.first { $0.id == item.accountID }
                    LabeledContent("账户", value: account?.name ?? "原账户")
                    PlanValueLine(item.kind.title, amount: Yuan.format(item.amountFen), emphasis: true)
                    if let name = item.billName { LabeledContent("关联待付", value: name) }
                    LabeledContent("状态", value: item.statusTitle).accessibilityIdentifier("fund.status")
                    if item.settledFen > 0 {
                        PlanValueLine(item.kind == .refund ? "已退款" : "已结算", amount: Yuan.format(item.settledFen))
                        if item.isOpen {
                            PlanValueLine("待退回", amount: Yuan.format(item.remainingFen))
                        } else if item.kind == .deposit && item.amountFen > item.settledFen {
                            PlanValueLine("已退回", amount: Yuan.format(item.amountFen - item.settledFen))
                        }
                    }
                    LabeledContent("发生时间", value: item.startedAt.ledgerTime)
                    if let day = item.expectedOn {
                        let late = item.isOverdue(on: snapshot.plan.window.today)
                        LabeledContent(late ? "已超过预计日" : "预计日期", value: day)
                            .foregroundStyle(late ? FolioTheme.warning : FolioTheme.text)
                    }
                    if let provider = item.provider { LabeledContent("账单来源", value: provider.name) }
                    if let expenseID = item.expenseID,
                        let original = snapshot.entries.first(where: { $0.id == expenseID })
                    {
                        LabeledContent("原消费", value: "\(original.title) · \(original.businessDay)")
                    }
                }
                if item.isOpen {
                    Section("更新进度") {
                        if !item.isProcessing && item.settledFen == 0
                            && [.hold, .preauthorization, .refund].contains(item.kind)
                        {
                            action(.processing, for: item)
                        }
                        action(.settled, for: item)
                        action(item.kind == .refund ? .failed : .released, for: item)
                    }
                    .disabled(session.saving)
                }
                Section("跟踪记录") {
                    ForEach(item.events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 5) {
                            let title = event.reversed ? "已撤销 · \(event.action.title)" : event.action.title
                            if event.amountFen > 0 {
                                PlanValueLine(title, amount: Yuan.format(event.amountFen))
                            } else {
                                Text(title)
                            }
                            Text(event.automatic ? "\(event.businessDay) · 自动核销" : event.businessDay)
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            if let openEntry, let id = event.transactionID,
                                let entry = snapshot.entries.first(where: { $0.id == id })
                            {
                                Button("查看关联账单") { openEntry(entry) }.font(FolioFont.detail)
                            }
                        }
                    }
                    LabeledContent("开始跟踪", value: item.businessDay)
                }
            }
            .privacySensitive()
            .navigationTitle(item.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $operation) { selected in
                AmountVisibilityGate {
                    FundActionEditor(
                        snapshot: snapshot, item: selected.item, action: selected.action, request: selected.id)
                }
            }
        } else {
            ContentUnavailableView("跟踪记录已变化", systemImage: "clock.arrow.circlepath")
        }
    }

    private func action(_ action: FundAction, for item: FundItem) -> some View {
        Button(item.actionTitle(action)) { operation = Operation(item: item, action: action) }
            .accessibilityIdentifier("fund.\(action.rawValue)")
    }
}
