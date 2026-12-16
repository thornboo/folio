import SwiftUI

struct CreditAccountView: View {
    let card: CreditAccount
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    private var today: String { BusinessDay.local(Date()) }

    var body: some View {
        let style = FolioCategoryStyle.forAccount(card.kind)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                FolioCard(padding: 20, cornerRadius: 24) {
                    VStack(alignment: .leading, spacing: 14) {
                        CreditSummary(
                            title: "总欠款", amount: card.outstandingFen, identifier: "credit.total",
                            left: ("未出账", card.unbilledFen), right: ("已出账待还", card.billedFen), hidden: hidden
                        )

                        if !hidden, let limit = card.limitFen, limit > 0 {
                            let ratio = Double(card.outstandingFen) / Double(limit)
                            VStack(spacing: 6) {
                                FolioProgressBar(
                                    fraction: ratio,
                                    tint: ratio > 0.85 ? FolioTheme.warning : style.color,
                                    height: 7
                                )
                                HStack {
                                    Text("总额度 \(Yuan.format(limit))")
                                    Spacer()
                                    if let available = card.availableFen {
                                        Text("可用 \(Yuan.format(available))")
                                    }
                                }
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                present(.record(card.id))
                            } label: {
                                Label("记消费", systemImage: "plus")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(FolioTheme.accent)
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(FolioTheme.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("credit.purchase")

                            if !card.unbilled.isEmpty {
                                let disabled = (card.statements.first?.closesOn ?? "") >= today
                                Button {
                                    present(.close(card.id))
                                } label: {
                                    Text("核对出账")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(disabled ? FolioTheme.accent.opacity(0.35) : FolioTheme.accent)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(disabled)
                                .accessibilityIdentifier("credit.close")
                            }
                        }

                        if !hidden && !card.unbilled.isEmpty, let day = card.suggestedClosingDay {
                            Text(day > today ? "预计 \(day) 出账，以平台实际账单为准。" : "预计出账日 \(day)，可核对平台账单。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !card.statements.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FolioSectionHeader("已出账单", subtitle: "\(card.statements.count) 期")
                        FolioCard(padding: 6, cornerRadius: 22) {
                            VStack(spacing: 0) {
                                ForEach(Array(card.statements.enumerated()), id: \.element.id) { index, bill in
                                    NavigationLink(value: LedgerDestination.statement(card.id, bill.id)) {
                                        HStack(spacing: 12) {
                                            FolioIconBadge(
                                                symbol: bill.isPaid ? "checkmark.circle.fill" : "doc.text.fill",
                                                color: bill.isPaid ? FolioTheme.positive : style.color,
                                                size: 38
                                            )
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("\(bill.closesOn) 账单")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text("还款日 \(bill.dueOn)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 8)
                                            VStack(alignment: .trailing, spacing: 3) {
                                                Text(
                                                    hidden ? "••••" : Yuan.format(bill.isPaid ? bill.amountFen : bill.remainingFen)
                                                )
                                                .font(.subheadline.weight(.bold))
                                                .monospacedDigit()
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.6)
                                                StatementStatus(bill: bill)
                                            }
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.bold())
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 12)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier(bill.isPaid ? "statement.paid" : "statement.open")

                                    if index < card.statements.count - 1 {
                                        FolioDivider(inset: 62)
                                    }
                                }
                            }
                        }
                    }
                }

                if !card.unbilled.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FolioSectionHeader("未出账明细", subtitle: "\(card.unbilled.count) 笔")
                        FolioCard(padding: 6, cornerRadius: 22) {
                            VStack(spacing: 0) {
                                let reversedItems = Array(card.unbilled.reversed())
                                ForEach(Array(reversedItems.enumerated()), id: \.element.id) { index, item in
                                    CreditItemRow(
                                        item: item, hidden: hidden,
                                        entry: snapshot.entries.first { $0.id == item.id },
                                        present: present
                                    )
                                    .padding(.horizontal, 10)
                                    if index < reversedItems.count - 1 {
                                        FolioDivider(inset: 62)
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    FolioSectionHeader("账户信息")
                    FolioCard(padding: 16, cornerRadius: 22) {
                        VStack(spacing: 12) {
                            if let available = card.availableFen {
                                LabeledContent("可用额度", value: hidden ? "••••" : Yuan.format(available))
                                    .font(.subheadline)
                                if card.overLimitFen > 0 {
                                    LabeledContent("超出额度", value: hidden ? "••••" : Yuan.format(card.overLimitFen))
                                        .font(.subheadline)
                                        .foregroundStyle(FolioTheme.warning)
                                }
                                FolioDivider(inset: 0)
                            }
                            LabeledContent("账单日", value: "每月 \(card.statementDay) 日").font(.subheadline)
                            FolioDivider(inset: 0)
                            LabeledContent("还款日", value: "每月 \(card.paymentDay) 日").font(.subheadline)
                            FolioDivider(inset: 0)
                            LabeledContent("默认还款账户", value: snapshot.accounts.first { $0.id == card.payFromID }?.name ?? "每次选择")
                                .font(.subheadline)
                            FolioDivider(inset: 0)
                            NavigationLink(value: LedgerDestination.history(.account(card.id))) {
                                HStack {
                                    Text("查看全部流水").font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("credit.history")
                        }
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
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("设置") { present(.settings(card.id)) }
                .accessibilityIdentifier("credit.settings")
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
        let color: Color = bill.isPaid ? FolioTheme.positive : overdue ? FolioTheme.warning : FolioTheme.accent
        Text(bill.isPaid ? "已还清" : overdue ? "已逾期" : bill.paidFen > 0 ? "部分已还" : "待还款")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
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
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text(hidden ? "••••••" : Yuan.format(amount))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .accessibilityIdentifier(identifier)
            HStack(spacing: 14) {
                column(left, identifier: identifier + ".left")
                Rectangle().fill(FolioTheme.border).frame(width: 1, height: 32)
                column(right, identifier: identifier + ".right")
            }
            .padding(.top, 6)
        }
        .monospacedDigit()
        .privacySensitive()
    }

    private func column(_ value: (String, Int64), identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value.0).font(.caption).foregroundStyle(.secondary)
            Text(hidden ? "••••" : Yuan.format(value.1))
                .font(.headline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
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
        } else {
            HStack(spacing: 12) {
                FolioIconBadge(symbol: "clock.arrow.circlepath", color: .secondary, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.isOpening ? "期初欠款" : item.memo ?? "消费")
                        .font(.subheadline.weight(.semibold))
                    Text(item.businessDay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(hidden ? "••••" : Yuan.format(item.amountFen))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
            }
            .padding(.vertical, 10)
        }
    }
}
