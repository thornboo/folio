import SwiftUI

struct SpendingComparisonView: View {
    let comparison: SmallSpendingAnalysis
    let today: String

    private var current: SmallSpending { comparison.current }
    private var previous: SmallSpending { comparison.previous }
    private var change: String {
        if previous.entries.isEmpty { return "前 30 天没有小额消费记录" }
        let delta = comparison.deltaFen
        if delta == 0 { return "和前 30 天持平" }
        return "比前 30 天\(delta > 0 ? "多" : "少") \(Yuan.format(abs(delta)))"
    }

    var body: some View {
        FolioCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("近 30 天净支出").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Text("单笔 ≤ \(Yuan.format(comparison.limitFen))").font(.caption).foregroundStyle(.secondary)
                }
                Text(Yuan.format(current.totalFen))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.45)
                    .accessibilityIdentifier("finance.small.total")
                Text(change).font(.subheadline.weight(.semibold))
                    .foregroundStyle(comparison.isRising ? FolioTheme.warning : Color.secondary)
                    .accessibilityIdentifier("finance.small.change")
                period(current, end: today, color: FolioTheme.accent)
                period(previous, end: comparison.previousEndDay, color: .secondary)
                if let average = comparison.averageTicketFen {
                    FolioDivider(inset: 0)
                    Text("近 30 天有 \(comparison.activeDays) 天发生小额消费，平均每笔 \(Yuan.format(average))。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        if let group = comparison.frequentGroup ?? comparison.leadingGroup {
            NavigationLink(value: LedgerDestination.smallSpending(group.id)) {
                FolioCard(padding: 16) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "arrow.triangle.2.circlepath", color: FolioTheme.accent, size: 38)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.id).font(.headline).foregroundStyle(.primary).lineLimit(2)
                            Text("同名消费 \(group.entries.count) 笔 · 共 \(Yuan.format(group.totalFen))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("finance.small.group")
        }
        if !comparison.categories.isEmpty {
            FolioCard {
                VStack(alignment: .leading, spacing: 14) {
                    FolioSectionHeader("小额消费去向", subtitle: "按一级分类")
                    if let category = comparison.leadingIncrease {
                        Text("「\(category.id)」增加最多，比前 30 天多 \(Yuan.format(category.changeFen))。")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("finance.small.driver")
                    }
                    ForEach(comparison.categories) { category in
                        categoryRow(category)
                    }
                }
            }
        }
        AnalysisLink("查看小额明细与单笔上限", to: .smallSpending(nil), id: "finance.small.all")
        Text("只比较已入账记录。按原价筛选，合计扣掉退款。转账、还款、已撤销和待确认的流水不参与比较。两期入账范围不同时，变化可能来自补记或漏记。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func period(_ period: SmallSpending, end: String, color: Color) -> some View {
        let maximum = max(1, current.totalFen, previous.totalFen)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(period.startDay) 至 \(end)").foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text("\(period.entries.count) 笔 · \(Yuan.format(period.totalFen))")
                    .fontWeight(.medium).monospacedDigit().multilineTextAlignment(.trailing)
            }
            .font(.caption)
            FolioProgressBar(fraction: Double(period.totalFen) / Double(maximum), tint: color)
        }
    }

    private func categoryRow(_ category: SmallSpendingAnalysis.Category) -> some View {
        let style = FolioCategoryStyle.forCategory(category.id)
        let share = Double(category.totalFen) / Double(max(1, current.totalFen))
        return HStack(spacing: 12) {
            FolioIconBadge(symbol: style.symbol, color: style.color, size: 34)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(category.id).fontWeight(.medium)
                    Text("\(category.count) 笔").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(Yuan.format(category.totalFen)).fontWeight(.semibold).monospacedDigit()
                }
                .font(.subheadline)
                FolioProgressBar(fraction: share, tint: style.color, height: 6)
            }
        }
    }
}
