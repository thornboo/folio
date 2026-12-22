import SwiftUI

struct FinancingCenterLink: View {
    let snapshot: LedgerSnapshot
    let hidden: Bool
    var cardID: String?

    var body: some View {
        NavigationLink(value: LedgerDestination.financing(cardID)) {
            FolioLedgerLine(symbol: "calendar.badge.clock", tint: FolioTheme.accent, disclosure: true) {
                Text(cardID == nil ? "分期与借贷" : "本卡分期").font(FolioFont.headline)
                Text(cardID == nil ? "消费分期、贷款与个人往来" : "未出账消费或已出账账单转分期")
                    .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
            } value: {
                if !hidden {
                    let count = snapshot.financingPlans.count {
                        !$0.isPaid && (cardID == nil || $0.accountID == cardID)
                    }
                    if count > 0 {
                        Text("\(count) 笔进行中").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(cardID == nil ? "wallet.financing" : "credit.financing")
    }
}

struct FinancingCenter: View {
    let snapshot: LedgerSnapshot
    let cardID: String?
    let present: (LedgerSheet) -> Void
    @Environment(LedgerSession.self) private var session

    var body: some View {
        let plans = snapshot.financingPlans.filter { cardID == nil || $0.accountID == cardID }
        let active = plans.filter { !$0.isPaid }.sorted {
            ($0.nextPeriod?.dueOn ?? "9999-12-31", $0.name) < ($1.nextPeriod?.dueOn ?? "9999-12-31", $1.name)
        }
        let noCash = snapshot.accounts.isEmpty
        List {
            Section {
                if let card = snapshot.creditAccounts.first(where: { $0.id == cardID }) {
                    LabeledContent("信用账户", value: card.name)
                }
                Button {
                    present(noCash ? .account(.bank) : .newFinancing(cardID: cardID))
                } label: {
                    Label(noCash ? "添加现金账户" : (cardID == nil ? "新增分期或借贷" : "登记分期"), systemImage: "plus")
                }
                .disabled(session.saving)
                .accessibilityIdentifier("financing.add")
            } footer: {
                if noCash {
                    Text("先添加现金账户，用于放款、还款或收款。")
                } else if cardID != nil {
                    Text("选择一笔未出账消费或一期已出账账单，将剩余本金转为分期。")
                } else {
                    Text("借入和借出的本金不计收支。借出款收回前不计入可用现金。")
                }
            }
            if plans.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "calendar.badge.clock")
            }
            rows("待还款", plans: active.filter { !$0.kind.isReceivable })
            rows("待收款", plans: active.filter { $0.kind.isReceivable })
            rows("已结清", plans: plans.filter(\.isPaid))
        }
        .privacySensitive()
        .navigationTitle(cardID == nil ? "分期与借贷" : "本卡分期")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func rows(_ title: String, plans: [FinancingPlan]) -> some View {
        if !plans.isEmpty {
            Section(title) {
                ForEach(plans) { plan in
                    NavigationLink(value: LedgerDestination.financingPlan(plan.id)) {
                        let day = plan.nextPeriod?.dueOn
                        let late = day.map { $0 < snapshot.plan.window.today } ?? false
                        let card = snapshot.creditAccounts.first { $0.id == plan.accountID }
                        FolioLedgerLine(
                            symbol: plan.isPaid ? "checkmark.circle" : (late ? "exclamationmark.circle" : "calendar"),
                            tint: late ? FolioTheme.warning : FolioTheme.accent
                        ) {
                            Text(plan.name).font(FolioFont.headline)
                            Text([plan.kind.title, card?.name].compactMap { $0 }.joined(separator: " · "))
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                            if !plan.isPaid {
                                Text(day.map { "\($0) \(late ? "已逾期" : "到期")" } ?? "未约定日期")
                                    .font(FolioFont.caption)
                                    .foregroundStyle(late ? FolioTheme.warning : FolioTheme.secondaryText)
                            }
                        } value: {
                            FolioLedgerAmount(Yuan.format(plan.isPaid ? plan.terms.principalFen : plan.remainingFen))
                                .font(FolioFont.amount)
                            Text(plan.isPaid ? "原本金" : (plan.kind.isReceivable ? "剩余应收" : "剩余应还"))
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("financing.item")
                }
            }
        }
    }
}
