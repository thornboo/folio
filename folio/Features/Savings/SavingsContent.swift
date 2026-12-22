import SwiftUI

struct SavingsContent: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var creating: Bool
    let onOpenSettings: () -> Void

    private var book: SavingsBook { snapshot.savings }

    var body: some View {
        VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
            FolioPlanSummary(
                title: "储蓄总额", amount: hidden ? "••••••" : Yuan.format(book.totalFen),
                amountID: "savings.total"
            ) {
                SavingsMonthlyNet(amount: book.monthlyNetFen, hidden: hidden, id: "savings.monthlyNet")
                if !book.goals.isEmpty {
                    Text("原卡预留后再关联转账，只从可支配金额里扣除新增的部分。")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }

            if book.goals.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    FolioSectionHeader("储蓄目标", subtitle: "\(book.goals.count) 项")
                        .padding(.horizontal, 4)
                    FolioCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(book.goals) { goal in
                                if goal.id != book.goals.first?.id { FolioDivider() }
                                NavigationLink(value: LedgerDestination.savingsGoal(goal.id)) {
                                    goalRow(goal)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("savings.row.\(goal.draft.name)")
                            }
                        }
                        .padding(.horizontal, FolioLayout.cardInset)
                    }
                }
                if !hidden && book.goals.contains(where: { $0.draft.hasSchedule && !$0.draft.paused }) {
                    guidance
                }
            }
        }
    }

    private var emptyState: some View {
        FolioCard(padding: FolioLayout.widePageInset) {
            VStack(spacing: FolioLayout.rowGap) {
                FolioIconBadge(symbol: "target", color: FolioTheme.transfer, size: 52)
                Text("先定一个储蓄目标").font(FolioFont.section)
                Text("钱可以留在原卡，也可以关联已记的转账。同一笔钱只预留一次。")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                Button {
                    creating = true
                } label: {
                    Label("新建储蓄目标", systemImage: "plus")
                }
                .buttonStyle(FolioPrimaryActionStyle())
                .padding(.top, 4)
                .accessibilityIdentifier("savings.first")
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }

    private func goalRow(_ goal: SavingsGoal) -> some View {
        let draft = goal.draft
        return VStack(alignment: .leading, spacing: 0) {
            FolioLedgerLine(symbol: draft.targetFen == nil ? "banknote" : "target",
                            tint: FolioTheme.transfer, disclosure: true) {
                Text(draft.name).font(FolioFont.headline)
                if !hidden, let target = draft.targetFen {
                    Text("目标 \(Yuan.format(target))")
                        .font(FolioFont.caption).monospacedDigit()
                        .foregroundStyle(FolioTheme.secondaryText).privacySensitive()
                }
                if draft.paused {
                    Text("建议已暂停").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } else if let day = draft.targetDay {
                    Text("\(day) 前").font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            } value: {
                FolioLedgerAmount(hidden ? "••••" : Yuan.format(goal.reservedFen))
                    .font(FolioFont.amount)
                    .foregroundStyle(hidden ? FolioTheme.secondaryText : FolioTheme.text)
                    .accessibilityLabel(hidden ? "金额已隐藏" : "已存 \(Yuan.format(goal.reservedFen))")
                if !hidden, let target = draft.targetFen {
                    FolioLedgerAmount(goal.gapLabel(to: target))
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } else if !hidden {
                    FolioLedgerAmount("本月净存入 \(Yuan.format(goal.monthlyNetFen))")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            if !hidden, let target = draft.targetFen {
                FolioProgressBar(fraction: Double(goal.reservedFen) / Double(target), height: 6)
                    .padding(.leading, 50)
                    .padding(.bottom, FolioLayout.rowGap)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var guidance: some View {
        if snapshot.plan.projection == nil {
            Text(snapshot.plan.issue?.errorDescription ?? "添加现金账户后就可以预留储蓄。")
                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
        } else if !snapshot.imports.pending.isEmpty || !snapshot.plan.gaps.isEmpty {
            Label("有账单待确认或扣款账户余额不足，请核对后再安排储蓄。", systemImage: "exclamationmark.triangle")
                .font(FolioFont.caption).foregroundStyle(FolioTheme.warning)
        } else if snapshot.plan.livingCostFen == nil {
            Button(action: onOpenSettings) {
                FolioCard(padding: 0) {
                    FolioLedgerLine(symbol: "slider.horizontal.3", tint: FolioTheme.accent, disclosure: true) {
                        Text("设置基本生活费").font(FolioFont.headline)
                        Text("留足日常开销后，查看本月储蓄建议。")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    } value: { EmptyView() }
                    .padding(.horizontal, FolioLayout.cardInset)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("savings.settings")
        }
    }
}

extension SavingsDraft {
    var hasSchedule: Bool { monthlyFen != nil || incomePercent != nil }
}

extension SavingsGoal {
    func gapLabel(to target: Int64) -> String {
        reservedFen >= target ? "已达成目标" : "还差 \(Yuan.format(target - reservedFen))"
    }
}

struct SavingsMonthlyNet: View {
    let amount: Int64
    let hidden: Bool
    let id: String

    var body: some View {
        let label = Text("本月净存入").font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
        let value = FolioLedgerAmount(hidden ? "••••" : (amount > 0 ? "+" : "") + Yuan.format(amount))
            .font(FolioFont.amount).foregroundStyle(FolioTheme.text)
            .accessibilityIdentifier(id)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                label.fixedSize()
                Spacer(minLength: 8)
                value.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                value
            }
        }
    }
}
