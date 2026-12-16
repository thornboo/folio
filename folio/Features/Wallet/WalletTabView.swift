import SwiftUI

struct WalletTabView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    private var netFen: Int64? {
        guard let cash = snapshot.cashFen else { return nil }
        let debt = snapshot.creditDebtFen ?? 0
        let (result, overflow) = cash.subtractingReportingOverflow(debt)
        return overflow ? nil : result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                netOverviewCard
                cashSection
                creditSection
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
    }

    private var netOverviewCard: some View {
        FolioCard(padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("净资金")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button {
                        hidden.toggle()
                    } label: {
                        Image(systemName: hidden ? "eye.slash" : "eye")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
                    .accessibilityIdentifier("wallet.mask")
                    Text("\(snapshot.accounts.count + snapshot.creditAccounts.count) 个账户")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(FolioTheme.cardSecondary, in: Capsule())
                    Spacer()
                    Button {
                        push(.settings)
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(FolioTheme.cardSecondary, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                    .accessibilityIdentifier("wallet.settings")
                }

                Text(hidden ? "••••••" : (netFen.map(Yuan.format) ?? (snapshot.accounts.isEmpty ? "待添加现金账户" : "待核对")))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .privacySensitive()

                Rectangle().fill(FolioTheme.border).frame(height: 1)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("可用现金", systemImage: "banknote.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(FolioTheme.positive)
                        Text(hidden ? "••••••" : (snapshot.accounts.isEmpty ? "未添加" : snapshot.cashFen.map(Yuan.format) ?? "待核对"))
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .accessibilityIdentifier("wallet.cash")
                            .privacySensitive()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle().fill(FolioTheme.border).frame(width: 1, height: 36)

                    VStack(alignment: .leading, spacing: 4) {
                        Label("信用欠款", systemImage: "creditcard.fill")
                            .symbolRenderingMode(.hierarchical)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color(red: 0.40, green: 0.34, blue: 0.92))
                        Text(hidden ? "••••••" : (snapshot.creditAccounts.isEmpty ? "¥0.00" : snapshot.creditDebtFen.map(Yuan.format) ?? "待核对"))
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .accessibilityIdentifier("wallet.debt")
                            .privacySensitive()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var cashSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FolioSectionHeader("现金与储蓄") {
                Button {
                    present(.account(.bank))
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(FolioTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.addAccount")
            }

            if snapshot.accounts.isEmpty {
                FolioCard(padding: 16, cornerRadius: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("还没有现金或银行卡账户")
                            .font(.subheadline.weight(.semibold))
                        Text("添加银行卡、微信或现金余额后，可以自动计算每天能花多少钱，也可以用来还信用卡。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                FolioCard(padding: 6) {
                    VStack(spacing: 0) {
                        ForEach(Array(snapshot.accounts.enumerated()), id: \.element.id) { index, account in
                            let style = FolioCategoryStyle.forAccount(account.kind)
                            Button {
                                push(.history(.account(account.id)))
                            } label: {
                                HStack(spacing: 12) {
                                    FolioIconBadge(symbol: style.symbol, color: style.color, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(account.kind.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    Text(hidden ? "••••" : Yuan.format(account.balanceFen))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                        .privacySensitive()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("account.\(account.name)")

                            if index < snapshot.accounts.count - 1 {
                                FolioDivider(inset: 64)
                            }
                        }
                    }
                }
            }
        }
    }

    private var creditSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FolioSectionHeader("花呗与信用卡") {
                Button {
                    present(.account(.payLater))
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(FolioTheme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(FolioTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.addCredit")
            }

            if snapshot.creditAccounts.isEmpty {
                Button {
                    present(.account(.payLater))
                } label: {
                    FolioCard(padding: 16, cornerRadius: 20) {
                        HStack(spacing: 12) {
                            FolioIconBadge(symbol: "creditcard.fill", color: Color(red: 0.40, green: 0.34, blue: 0.92), size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("添加花呗或信用卡")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("自动跟踪账单日、还款日与待还金额")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(FolioTheme.accent)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 12) {
                    ForEach(snapshot.creditAccounts) { card in
                        creditCardTile(card)
                    }
                }
            }
        }
    }

    private func creditCardTile(_ card: CreditAccount) -> some View {
        let style = FolioCategoryStyle.forAccount(card.kind)
        let today = BusinessDay.local(Date())
        return Button {
            push(.credit(card.id))
        } label: {
            FolioCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: style.symbol, color: style.color, size: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.name)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let bill = card.nextUnpaid {
                                let overdue = bill.isOverdue(on: today)
                                Text("\(bill.dueOn) 应还 \(hidden ? "••••" : Yuan.format(bill.remainingFen))")
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(overdue ? FolioTheme.warning : .secondary)
                            } else {
                                Text(card.unbilledFen > 0 ? "未出账 · 每月 \(card.paymentDay) 日还款" : "已结清")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(hidden ? "••••" : Yuan.format(card.outstandingFen))
                                .font(.headline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .privacySensitive()
                            Text("总欠款")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                    }

                    if !hidden, let limit = card.limitFen, limit > 0 {
                        let ratio = Double(card.outstandingFen) / Double(limit)
                        VStack(spacing: 5) {
                            FolioProgressBar(
                                fraction: ratio,
                                tint: ratio > 0.85 ? FolioTheme.warning : style.color,
                                height: 6
                            )
                            HStack {
                                Text("已用 \(Int(min(ratio, 1) * 100))%")
                                Spacer()
                                if let available = card.availableFen {
                                    Text("可用额度 \(Yuan.format(available))")
                                }
                            }
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("credit.\(card.name)")
    }
}
