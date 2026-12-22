import SwiftUI

struct CreditStatementView: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dismiss) private var dismiss
    let card: CreditAccount
    let bill: CreditStatement
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    @State private var confirming = false
    @State private var issue: String?
    @State private var request = UUID()

    private var receipts: [LedgerEntry] {
        snapshot.entries.filter { $0.kind == .repayment && $0.statementID == bill.id && !$0.isReversed }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                summary
                CreditGroup(title: "还款记录", items: receipts, unit: "笔") { entry in
                    EntryRow(entry: entry, hidden: hidden, showTime: true) { present(.detail(entry)) }
                }
                CreditGroup(title: "\(bill.closesOn) 出账明细", items: bill.items, unit: "笔") { item in
                    CreditItemRow(
                        item: item, hidden: hidden,
                        entry: snapshot.entries.first { $0.id == item.id }, present: present)
                }

                if !bill.hasPaymentHistory && bill.financedFen == 0 && card.statements.first?.id == bill.id {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(role: .destructive) {
                            confirming = true
                        } label: {
                            Label("重新核对本期出账", systemImage: "arrow.uturn.backward")
                                .font(FolioFont.headline)
                                .foregroundStyle(FolioTheme.danger)
                                .frame(maxWidth: .infinity, minHeight: FolioLayout.minActionHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(session.saving || hidden)
                        .accessibilityIdentifier("statement.withdraw")
                        .confirmationDialog("撤回本次出账？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认撤回", role: .destructive) { withdraw() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("消费项目会回到未出账列表，不影响原消费和现金余额。")
                        }
                        Text("仅最新一期且尚未还款的账单可撤回重新核对。")
                            .font(FolioFont.caption)
                            .foregroundStyle(FolioTheme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("\(card.name)账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CreditVisibilityButton(hidden: $hidden) }
        .alert("无法撤回", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var summary: some View {
        let overdue = bill.isOverdue(on: BusinessDay.local(Date()))
        return FolioPlanSummary(
            title: "本期剩余应还", amount: hidden ? "••••••" : Yuan.format(bill.remainingFen),
            amountID: "statement.remaining", tint: !hidden && overdue ? FolioTheme.warning : FolioTheme.text
        ) {
            FolioAmountPair(
                leftTitle: "账单金额", leftValue: hidden ? "••••••" : Yuan.format(bill.amountFen),
                leftID: "statement.remaining.left",
                rightTitle: "已还金额", rightValue: hidden ? "••••••" : Yuan.format(bill.paidFen),
                rightID: "statement.remaining.right")
            if !hidden && bill.amountFen > 0 {
                if bill.refundedFen > 0 {
                    PlanValueLine("原消费累计退款（含出账前）", amount: Yuan.format(bill.refundedFen))
                }
                if bill.financedFen > 0 {
                    PlanValueLine("已转分期本金", amount: Yuan.format(bill.financedFen))
                        .accessibilityIdentifier("statement.financed")
                }
                let adjustment = bill.amountFen - bill.paidFen - bill.financedFen - bill.remainingFen
                if adjustment > 0 {
                    PlanValueLine("出账后抵扣", amount: Yuan.format(adjustment))
                } else if adjustment < 0 {
                    PlanValueLine("抵扣减少后补计", amount: Yuan.format(-adjustment))
                }
                FolioProgressBar(
                    fraction: max(0, 1 - Double(bill.remainingFen) / Double(bill.amountFen)),
                    tint: bill.isPaid ? FolioTheme.positive : FolioTheme.accent, height: 6)
            }
            HStack(spacing: FolioLayout.rowGap) {
                Label("还款日 \(bill.dueOn)", systemImage: "calendar")
                    .font(FolioFont.detail)
                    .foregroundStyle(overdue ? FolioTheme.warning : FolioTheme.secondaryText)
                Spacer(minLength: 0)
                StatementStatus(bill: bill)
            }
            if !bill.isPaid || (bill.financedFen == 0 && card.allowsEarlierPayment(bill)) {
                Button(snapshot.accounts.isEmpty ? "添加还款账户" : (bill.isPaid ? "补录抵扣前的还款" : "记一笔还款")) {
                    present(snapshot.accounts.isEmpty ? .account(.bank) : .repay(card.id, bill.id))
                }
                .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                .accessibilityIdentifier("statement.repay")
            }
            if bill.financedFen == 0 && bill.remainingFen >= 2 && !snapshot.accounts.isEmpty {
                Button("剩余应还转分期") {
                    present(.newFinancing(cardID: card.id, statementID: bill.id))
                }
                .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                .accessibilityIdentifier("statement.finance")
            }
            if let contract = snapshot.financingPlans.first(where: { $0.kind == .statement && $0.sourceID == bill.id })
            {
                NavigationLink("查看分期明细", value: LedgerDestination.financingPlan(contract.id))
                    .frame(minHeight: FolioLayout.minHit)
                    .accessibilityIdentifier("statement.installments")
            }
        }
    }

    private func withdraw() {
        Task {
            do {
                try await session.save { store in
                    try await store.withdrawStatement(statementID: bill.id, requestID: request)
                }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }
}
