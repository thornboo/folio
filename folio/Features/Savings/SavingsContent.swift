import SwiftUI

struct SavingsContent: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var creating: Bool
    let onOpenSettings: () -> Void

    private var book: SavingsBook { snapshot.savings }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SavingsBanner(
                balance: book.totalFen, monthly: book.monthlyNetFen, hidden: $hidden, isOverview: true)

            if book.goals.isEmpty {
                FolioCard(padding: 24) {
                    VStack(spacing: 12) {
                        FolioIconBadge(symbol: "banknote.fill", color: FolioTheme.positive, size: 52)
                        Text("先给存款起个名字").font(.headline)
                        Text("钱可以留在原卡，也可以关联已记的转账。同一笔钱只预留一次。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            creating = true
                        } label: {
                            Label("新建储蓄目标", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .frame(minHeight: 44)
                                .background(FolioTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityIdentifier("savings.first")
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    FolioSectionHeader("储蓄目标", subtitle: "\(book.goals.count) 项")
                    ForEach(book.goals) { goal in
                        NavigationLink(value: LedgerDestination.savingsGoal(goal.id)) {
                            goalCard(goal)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("savings.row.\(goal.draft.name)")
                    }
                }
                if !hidden && book.goals.contains(where: { $0.draft.hasSchedule && !$0.draft.paused }) {
                    guidance
                }
            }
        }
    }

    private func goalCard(_ goal: SavingsGoal) -> some View {
        let draft = goal.draft
        return FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(draft.name).font(.headline).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(hidden ? "••••" : Yuan.format(goal.reservedFen))
                        .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        .privacySensitive()
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                }
                if !hidden, let target = draft.targetFen {
                    FolioProgressBar(
                        fraction: Double(goal.reservedFen) / Double(target),
                        tint: goal.reservedFen >= target ? FolioTheme.positive : FolioTheme.accent)
                }
                HStack {
                    if hidden {
                        Text("金额已隐藏")
                    } else if let target = draft.targetFen {
                        Text(goal.reservedFen >= target ? "已达成目标" : "目标 \(Yuan.format(target))")
                    } else {
                        Text("本月净存入 \(Yuan.format(goal.monthlyNetFen))")
                    }
                    Spacer(minLength: 6)
                    if draft.paused {
                        Text("建议已暂停")
                    } else if let day = draft.targetDay {
                        Text(day)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .privacySensitive()
            }
        }
    }

    @ViewBuilder
    private var guidance: some View {
        if snapshot.plan.projection == nil {
            Text(snapshot.plan.issue?.errorDescription ?? "添加现金账户后就可以预留储蓄。")
                .font(.footnote).foregroundStyle(.secondary)
        } else if !snapshot.imports.pending.isEmpty || !snapshot.plan.gaps.isEmpty {
            Text("有账单待确认或扣款账户余额不足，请核对后再安排储蓄。")
                .font(.footnote).foregroundStyle(FolioTheme.warning)
        } else if snapshot.plan.livingCostFen == nil {
            Button(action: onOpenSettings) {
                FolioCard(padding: 15) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "slider.horizontal.3", color: FolioTheme.accent, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("设置基本生活费").font(.subheadline.weight(.semibold))
                            Text("留足日常开销后，查看本月储蓄建议。").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    }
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

struct SavingsBanner: View {
    let balance: Int64
    let monthly: Int64
    @Binding var hidden: Bool
    var isOverview = false

    var body: some View {
        LedgerBanner {
            HStack {
                Label(isOverview ? "储蓄总额" : "已存金额", systemImage: "banknote.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(FolioTheme.positive)
                if isOverview {
                    Spacer()
                    CreditVisibilityButton(hidden: $hidden).foregroundStyle(.secondary)
                }
            }
            Text(hidden ? "••••••" : Yuan.format(balance))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                .privacySensitive().accessibilityIdentifier(isOverview ? "savings.total" : "savings.value")
            HStack {
                Text("本月净存入")
                Text(hidden ? "••••" : (monthly > 0 ? "+" : "") + Yuan.format(monthly))
                    .fontWeight(.semibold).monospacedDigit()
                    .privacySensitive().accessibilityIdentifier(isOverview ? "savings.monthlyNet" : "savings.goalNet")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }
}
