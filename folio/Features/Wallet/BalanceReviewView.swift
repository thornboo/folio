import SwiftUI

struct BalanceCenter: View {
    let snapshot: LedgerSnapshot

    var body: some View {
        List {
            Section {
                ForEach(snapshot.balanceAccounts) { account in
                    let latest = snapshot.balanceChecks.first { $0.accountID == account.id }
                    NavigationLink(value: LedgerDestination.balance(account.id)) {
                        FolioLedgerLine(symbol: account.kind.symbol, tint: FolioTheme.accent) {
                            Text(account.name).font(FolioFont.headline)
                            Text(latest?.status ?? "尚未核对")
                                .font(FolioFont.caption)
                                .foregroundStyle(
                                    latest?.needsReview == true ? FolioTheme.warning : FolioTheme.secondaryText)
                        } value: {
                            FolioLedgerAmount(account.display(account.ledgerFen)).font(FolioFont.amount)
                        }
                    }
                }
            } header: {
                Text("选择要核对的账户")
            } footer: {
                Text("现金账户核对总余额，花呗和信用卡核对净欠款。直接校准只改变账户和资金计划，收支统计保持不变。")
            }
        }
        .privacySensitive()
        .navigationTitle("余额核对")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension BalanceCheck {
    fileprivate var status: String {
        if isAdjusted { return needsReview ? "调整后又有差额" : "已校准" }
        if reversedAt != nil { return needsReview ? "已撤销 · 待核对" : "调整已撤销" }
        if needsReview { return "有差额待核对" }
        if differenceFen == 0 { return "已相符" }
        return reviewedFen == observedFen ? "补账后已相符" : "历史差额"
    }
}

struct BalanceReviewView: View {
    let snapshot: LedgerSnapshot
    let account: BalanceAccount
    let present: (LedgerSheet) -> Void
    @Environment(LedgerSession.self) private var session
    @State private var recording = false
    @State private var action: Action?
    @State private var issue: String?

    private struct Action: Identifiable {
        let id = UUID()
        let check: BalanceCheck
        let revision: UUID
        let before: Int64
        let after: Int64
        var undo: Bool { check.isAdjusted }
    }

    private var history: [BalanceCheck] { snapshot.balanceChecks.filter { $0.accountID == account.id } }

    var body: some View {
        let records = history
        List {
            Section {
                LabeledContent(account.bookLabel, value: account.display(account.ledgerFen))
                Button(records.isEmpty ? "填写实际金额" : "重新核对") { recording = true }
                    .disabled(session.saving)
                    .accessibilityIdentifier("balance.new")
            } footer: {
                Text("以当前账户显示的金额为准。保存核对记录后，余额不会自动改变。")
            }
            if let latest = records.first {
                Section("最近一次核对") { details(latest) }
                if latest.needsReview {
                    if let difference = latest.remainingFen, difference != 0 {
                        let since = records.dropFirst().first { $0.isAdjusted || $0.differenceFen == 0 }?.checkedAt
                        BalanceLeads(
                            snapshot: snapshot, account: account, check: latest, difference: difference, since: since,
                            present: present
                        )
                        .id(snapshot.revision)
                    }
                    Section {
                        Button("补记交易") { present(.record(account.id)) }
                        if account.kind.isCredit {
                            NavigationLink("核对出账和还款", value: LedgerDestination.credit(account.id))
                        }
                        NavigationLink("查看待处理账单", value: LedgerDestination.imports)
                    } footer: {
                        Text("确认漏记或重复后，优先更正原流水。核对时点之后的新交易不会改变当时的差额。")
                    }
                }
                if latest.canAdjust {
                    Section {
                        if latest.ledgerFen == account.ledgerFen {
                            Button("按差额校准") { prepare(latest) }
                                .accessibilityIdentifier("balance.adjust")
                        } else {
                            Text("此后余额已有变化，请重新核对后再校准。").foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("只在无法还原真实流水时使用。若之后补录了同一笔交易，请核对是否需要撤销调整。")
                    }
                } else if latest.needsReview && !latest.isAdjusted {
                    Text("原记录已变化，请重新核对当前余额。").foregroundStyle(.secondary)
                }
            }
            if records.count > 1 {
                Section("历史核对与调整") {
                    ForEach(records.dropFirst()) { check in
                        DisclosureGroup {
                            details(check)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(check.checkedAt.formatted(date: .abbreviated, time: .shortened))
                                Text(check.status + " · " + account.change(check.differenceFen))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(account.name + " · 对账")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .disabled(session.saving)
        .sheet(isPresented: $recording) {
            AmountVisibilityGate { BalanceEditor(account: account) }
        }
        .confirmationDialog(
            action?.undo == true ? "撤销本次校准" : "确认校准",
            isPresented: Binding(
                get: { action != nil }, set: { if !$0 { action = nil } }),
            titleVisibility: .visible, presenting: action
        ) { item in
            Button(item.undo ? "撤销调整" : "确认校准", role: item.undo ? .destructive : nil) { commit(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            let from = account.display(item.before)
            let to = account.display(item.after)
            Text("\(account.name) · \(account.bookLabel)将从 \(from) 变为 \(to)。仅修改本机账本，保留其他交易，不计入收支。")
        }
        .alert("未能完成核对", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    @ViewBuilder private func details(_ check: BalanceCheck) -> some View {
        LabeledContent(check.status, value: check.checkedAt.formatted(date: .abbreviated, time: .standard))
        LabeledContent("当时账面", value: account.display(check.ledgerFen))
        LabeledContent("实际金额", value: account.display(check.observedFen))
        LabeledContent("原始差额", value: account.change(check.differenceFen))
        if let note = check.note { LabeledContent("备注", value: note) }
        if let adjusted = check.adjustedAt {
            LabeledContent("校准时间", value: adjusted.formatted(date: .abbreviated, time: .standard))
        }
        if let reversed = check.reversedAt {
            LabeledContent("撤销时间", value: reversed.formatted(date: .abbreviated, time: .standard))
        }
        if let residual = check.remainingFen, residual != check.differenceFen {
            LabeledContent("当前复核差额", value: account.change(residual))
                .foregroundStyle(check.needsReview ? FolioTheme.warning : FolioTheme.positive)
        }
        if check.isAdjusted {
            if check.needsReview {
                Text("核对时间之前的流水有变化，请先检查是否补记了同一笔金额。")
                    .font(.footnote).foregroundStyle(FolioTheme.warning)
            }
            Button("撤销这笔调整", role: .destructive) { prepare(check) }
                .accessibilityIdentifier("balance.undo")
        }
    }

    private func prepare(_ check: BalanceCheck) {
        let (after, overflow) = account.ledgerFen.subtractingReportingOverflow(check.differenceFen)
        if check.isAdjusted && (overflow || after == .min) {
            issue = messageForLedgerError(LedgerError.invalidAmount)
            return
        }
        action = Action(
            check: check, revision: snapshot.revision, before: account.ledgerFen,
            after: check.isAdjusted ? after : check.observedFen)
    }

    private func commit(_ action: Action) {
        Task {
            do {
                guard case .ready(let latest) = session.state, action.revision == latest.revision else {
                    throw BalanceCheckError.stale
                }
                try await session.save { store in
                    if action.undo, let id = action.check.adjustmentID {
                        try await store.undoBalanceAdjustment(
                            id: id, expectedLedgerFen: action.before, requestID: action.id)
                    } else {
                        try await store.adjustBalance(checkID: action.check.id, requestID: action.id)
                    }
                }
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
