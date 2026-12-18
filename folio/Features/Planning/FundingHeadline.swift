import SwiftUI

/// The chat and full plan should never disagree about whether an amount is safe.
struct FundingHeadline: View {
    let plan: FundingPlan
    let prefix: String

    private var main: (label: String, fen: Int64?, detail: String) {
        if plan.budgetGapFen > 0 {
            return ("本期资金缺口", plan.budgetGapFen, "先保住到期款项和基本生活费，暂缓增加预留。")
        }
        if let card = plan.strained.first {
            return ("\(card.name)还差", card.shortfallFen, "这张卡的余额无法同时覆盖已存和待付款，请先核对扣款账户。")
        }
        if plan.pendingCount > 0 {
            return ("有 \(plan.pendingCount) 笔待确认", nil, "先核对账单，再看能存多少。")
        }
        if plan.needsLivingCost, plan.intent == .balanced || plan.intent == .maximum {
            return ("还缺一项生活费设置", nil, "设好每天或每月必需的开销，才能算出还能存多少。")
        }
        if plan.shortOfRequestFen > 0 {
            let explanation: String
            if case .save = plan.intent, let maximum = plan.maximumFen {
                explanation = "按当前安排最多还能存 \(Yuan.format(maximum))。"
            } else {
                explanation = "请调低试算金额，或先核对本期的待付和预留。"
            }
            return ("距离试算目标还差", plan.shortOfRequestFen, explanation)
        }

        let today = "今天还可花 \(Yuan.format(plan.todayFen))"
        let summary =
            plan.weekDays > 1
            ? "\(today)，含今天的 \(plan.weekDays) 天共 \(Yuan.format(plan.weekFen))。" : "\(today)。"
        switch plan.intent {
        case .save:
            return ("存下后日均可花", plan.dailyFen, summary)
        case .daily:
            let detail = plan.raisedToLivingFloor ? "有些天的基本生活费更高，已按较高金额留足。" : summary
            return ("按这个花法还能存", plan.savingsFen, detail)
        case .maximum:
            return ("最多还能存", plan.savingsFen, "只留基本生活费，本期还可花 \(Yuan.format(plan.spendingFen))。")
        case .balanced:
            if plan.savingsFen > 0 { return ("本期建议再存", plan.savingsFen, summary) }
            if plan.wishesFen > 0 { return ("建议为心愿预留", plan.wishesFen, summary) }
            if plan.paceFen == nil, let ceiling = plan.maximumFen, ceiling > 0 {
                return ("本期日均可花", plan.dailyFen, "近期消费记录较少。留足基本生活费后，最多还能存 \(Yuan.format(ceiling))。")
            }
            return ("本期日均可花", plan.dailyFen, "按当前安排，先留足日常开销，暂缓增加预留。")
        }
    }

    var body: some View {
        let result = main
        VStack(alignment: .leading, spacing: 7) {
            Text(result.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(plan.canAllocate ? FolioTheme.accent : FolioTheme.warning)
                .accessibilityIdentifier("\(prefix).title")
            if let amount = result.fen {
                Text(Yuan.format(amount))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                    .accessibilityIdentifier("\(prefix).amount")
            }
            if plan.needsLivingCost && result.fen != nil && plan.budgetGapFen == 0 && plan.strained.isEmpty {
                Text("仅供试算，尚未预留基本生活费。").font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.warning)
            }
            Text(result.detail).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("\(prefix).insight")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
