import SwiftUI

struct CreditStatementView: View {
    @Environment(LedgerSession.self) private var session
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
        snapshot.entries.filter { $0.kind == .repayment && $0.statementID == bill.id }
    }

    var body: some View {
        List {
            Section {
                CreditSummary(
                    title: "本期剩余应还", amount: bill.remainingFen, identifier: "statement.remaining",
                    left: ("账单金额", bill.amountFen), right: ("已还金额", bill.paidFen), hidden: hidden)
                HStack {
                    Text("\(bill.dueOn) 到期").font(.subheadline)
                    Spacer()
                    StatementStatus(bill: bill)
                }
                if !bill.isPaid && !hidden {
                    Button {
                        if snapshot.accounts.isEmpty {
                            present(.account(.bank))
                        } else {
                            present(.repay(card.id, bill.id))
                        }
                    } label: {
                        Text(snapshot.accounts.isEmpty ? "添加还款账户" : "记录还款")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("statement.repay")
                }
            } footer: {
                if hidden && !bill.isPaid { Text("显示金额后可以登记还款。") }
            }
            if !receipts.isEmpty {
                Section("还款记录") {
                    ForEach(receipts) { entry in
                        EntryRow(entry: entry, hidden: hidden, showTime: true) { present(.detail(entry)) }
                            .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
                    }
                }
            }
            Section("\(bill.closesOn) 出账 · \(bill.items.count) 笔") {
                ForEach(bill.items) { item in
                    CreditItemRow(
                        item: item, hidden: hidden, entry: snapshot.entries.first { $0.id == item.id }, present: present
                    )
                }
            }
            if !bill.hasPaymentHistory && card.statements.first?.id == bill.id && !hidden {
                Section {
                    Button("撤回本次出账", role: .destructive) { confirming = true }
                        .disabled(session.saving)
                        .accessibilityIdentifier("statement.withdraw")
                        .confirmationDialog("撤回本次出账？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认撤回", role: .destructive) { withdraw() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("这些项目会回到未出账列表。原始消费、总欠款和现金余额保持不变。")
                        }
                } footer: {
                    Text("只有最新一期且从未记录还款的账单可以撤回。")
                }
            }
        }
        .navigationTitle("\(card.name)账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CreditVisibilityButton(hidden: $hidden) }
        .alert("无法撤回", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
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
