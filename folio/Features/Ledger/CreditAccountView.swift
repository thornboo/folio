import SwiftUI

struct CreditAccountView: View {
    let card: CreditAccount
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    private var today: String { BusinessDay.local(Date()) }

    var body: some View {
        List {
            Section {
                CreditSummary(
                    title: "总欠款", amount: card.outstandingFen, identifier: "credit.total",
                    left: ("未出账", card.unbilledFen), right: ("已出账待还", card.billedFen), hidden: hidden)
                HStack {
                    Button {
                        present(.record(card.id))
                    } label: {
                        Label("记消费", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .buttonStyle(.bordered).accessibilityIdentifier("credit.purchase")
                    if !card.unbilled.isEmpty && !hidden {
                        Button {
                            present(.close(card.id))
                        } label: {
                            Text("确认出账").frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled((card.statements.first?.closesOn ?? "") >= today)
                        .accessibilityIdentifier("credit.close")
                    }
                }
                .listRowSeparator(.hidden)
            } footer: {
                if hidden {
                    Text("显示金额后可核对账单、登记还款和修改额度。")
                } else if !card.unbilled.isEmpty, let day = card.suggestedClosingDay {
                    Text(day > today ? "预计 \(day) 出账，实际日期以平台账单为准。" : "预计出账日 \(day)，请对照平台账单确认。")
                }
            }
            if !card.statements.isEmpty {
                Section("已出账单") {
                    ForEach(card.statements) { bill in
                        NavigationLink(value: LedgerDestination.statement(card.id, bill.id)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("\(bill.closesOn) 账单").fontWeight(.medium)
                                    Text("还款日 \(bill.dueOn)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                VStack(alignment: .trailing, spacing: 5) {
                                    Text(
                                        hidden ? "••••" : Yuan.format(bill.isPaid ? bill.amountFen : bill.remainingFen)
                                    )
                                    .fontWeight(.medium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                                    StatementStatus(bill: bill)
                                }
                            }
                            .padding(.vertical, 4)
                        }.accessibilityIdentifier(bill.isPaid ? "statement.paid" : "statement.open")
                    }
                }
            }
            if !card.unbilled.isEmpty {
                Section("未出账明细 · \(card.unbilled.count) 笔") {
                    ForEach(card.unbilled.reversed()) { item in
                        CreditItemRow(
                            item: item, hidden: hidden, entry: snapshot.entries.first { $0.id == item.id },
                            present: present)
                    }
                }
            }
            Section {
                if let available = card.availableFen {
                    LabeledContent("可用额度", value: hidden ? "••••" : Yuan.format(available))
                    if card.overLimitFen > 0 {
                        LabeledContent("超出额度", value: hidden ? "••••" : Yuan.format(card.overLimitFen))
                            .foregroundStyle(.orange)
                    }
                }
                LabeledContent("账单日", value: "每月 \(card.statementDay) 日")
                LabeledContent("还款日", value: "每月 \(card.paymentDay) 日")
                LabeledContent("默认还款账户", value: snapshot.accounts.first { $0.id == card.payFromID }?.name ?? "每次选择")
                NavigationLink("全部流水", value: LedgerDestination.history(.account(card.id)))
                    .accessibilityIdentifier("credit.history")
            }
        }
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("设置") { present(.settings(card.id)) }
                .disabled(hidden).accessibilityIdentifier("credit.settings")
        }
    }
}

struct CreditVisibilityButton: View {
    @Binding var hidden: Bool
    var body: some View {
        Button {
            hidden.toggle()
        } label: {
            Image(systemName: hidden ? "eye.slash" : "eye")
        }
        .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
        .accessibilityIdentifier("credit.mask")
    }
}

struct StatementStatus: View {
    let bill: CreditStatement
    private var overdue: Bool { bill.isOverdue(on: BusinessDay.local(Date())) }
    var body: some View {
        Text(bill.isPaid ? "已还清" : overdue ? "已逾期" : bill.paidFen > 0 ? "部分已还" : "待还款")
            .font(.caption.weight(.medium))
            .foregroundStyle(bill.isPaid ? Color.secondary : overdue ? Color.orange : Color.blue)
    }
}

struct CreditSummary: View {
    let title: String
    let amount: Int64
    let identifier: String
    let left: (String, Int64)
    let right: (String, Int64)
    let hidden: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(hidden ? "••••••" : Yuan.format(amount))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.45)
                .accessibilityIdentifier(identifier)
            HStack(spacing: 14) {
                column(left, identifier: identifier + ".left")
                Divider()
                column(right, identifier: identifier + ".right")
            }.padding(.top, 8)
        }
        .monospacedDigit().privacySensitive().padding(.vertical, 9)
    }

    private func column(_ value: (String, Int64), identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value.0).font(.caption).foregroundStyle(.secondary)
            Text(hidden ? "••••" : Yuan.format(value.1))
                .font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CreditItemRow: View {
    let item: CreditItem
    let hidden: Bool
    let entry: LedgerEntry?
    let present: (LedgerSheet) -> Void
    var body: some View {
        if let entry {
            EntryRow(entry: entry, hidden: hidden, showTime: true) { present(.detail(entry)) }
                .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
        } else {
            LabeledContent(
                item.isOpening ? "期初欠款" : item.memo ?? "消费",
                value: hidden ? "••••" : Yuan.format(item.amountFen))
        }
    }
}
