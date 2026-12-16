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
        snapshot.entries.filter { $0.kind == .repayment && $0.statementID == bill.id && !$0.isReversed }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                FolioCard(padding: 20, cornerRadius: 24) {
                    VStack(alignment: .leading, spacing: 14) {
                        CreditSummary(
                            title: "本期剩余应还", amount: bill.remainingFen, identifier: "statement.remaining",
                            left: ("账单金额", bill.amountFen), right: ("已还金额", bill.paidFen), hidden: hidden
                        )

                        HStack {
                            Label("\(bill.dueOn) 到期", systemImage: "calendar")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            StatementStatus(bill: bill)
                        }

                        if !bill.isPaid {
                            Button {
                                if snapshot.accounts.isEmpty {
                                    present(.account(.bank))
                                } else {
                                    present(.repay(card.id, bill.id))
                                }
                            } label: {
                                Text(snapshot.accounts.isEmpty ? "添加还款账户" : "记一笔还款")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(FolioTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("statement.repay")
                        }
                    }
                }

                if !receipts.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FolioSectionHeader("还款记录", subtitle: "\(receipts.count) 笔")
                        FolioCard(padding: 6, cornerRadius: 22) {
                            VStack(spacing: 0) {
                                ForEach(Array(receipts.enumerated()), id: \.element.id) { index, entry in
                                    EntryRow(entry: entry, hidden: hidden, showTime: true) { present(.detail(entry)) }
                                        .padding(.horizontal, 10)
                                    if index < receipts.count - 1 {
                                        FolioDivider(inset: 62)
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    FolioSectionHeader("\(bill.closesOn) 出账明细", subtitle: "\(bill.items.count) 笔")
                    FolioCard(padding: 6, cornerRadius: 22) {
                        VStack(spacing: 0) {
                            ForEach(Array(bill.items.enumerated()), id: \.element.id) { index, item in
                                CreditItemRow(
                                    item: item, hidden: hidden,
                                    entry: snapshot.entries.first { $0.id == item.id },
                                    present: present
                                )
                                .padding(.horizontal, 10)
                                if index < bill.items.count - 1 {
                                    FolioDivider(inset: 62)
                                }
                            }
                        }
                    }
                }

                if !bill.hasPaymentHistory && card.statements.first?.id == bill.id {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(role: .destructive) {
                            confirming = true
                        } label: {
                            Label("重新核对本期出账", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(FolioTheme.danger)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(FolioTheme.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(session.saving)
                        .accessibilityIdentifier("statement.withdraw")
                        .confirmationDialog("撤回本次出账？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认撤回", role: .destructive) { withdraw() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("消费项目会回到未出账列表，不影响原消费和现金余额。")
                        }
                        Text("仅最新一期且尚未还款的账单可撤回重新核对。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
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
