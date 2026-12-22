import SwiftUI

struct QuestionBubble: View {
    let exchange: QuestionExchange
    let latest: Bool
    let openPlan: (FundingIntent) -> Void
    let show: (QuestionAnswer.Evidence) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: exchange.text)
                .font(.body)
                .padding(.vertical, 11).padding(.horizontal, 15)
                .background(FolioTheme.accentSoft, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 32)
                .accessibilityIdentifier(id("text"))
            FolioCard(padding: 17) {
                VStack(alignment: .leading, spacing: 12) {
                    switch exchange.response {
                    case .answer(let answer): result(answer)
                    case .plan(let plan):
                        FundingHeadline(plan: plan, prefix: idPrefix)
                        if plan.estimated {
                            Label("包含未出账的预估还款", systemImage: "clock")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Text("\(plan.window.usesPayday ? "发薪前" : "滚动周期") · \(plan.window.days) 天 · 本机试算，未预留")
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier(id("scope"))
                        FolioDivider(inset: 0)
                        Button {
                            openPlan(plan.intent)
                        } label: {
                            HStack {
                                Text("查看资金方案")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier(id("plan"))
                        .padding(.vertical, -6)
                    case .clarify(let message):
                        Label("换个问法", systemImage: "text.bubble")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                        Text(message)
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(id("clarify"))
                    }
                }
            }
        }
    }

    private var idPrefix: String { latest ? "questions" : "questions.earlier.\(exchange.id)" }

    private func id(_ name: String) -> String { "\(idPrefix).\(name)" }

    @ViewBuilder
    private func result(_ answer: QuestionAnswer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(answer.title)
                .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                .accessibilityIdentifier(id("title"))
            if let amount = answer.amountFen {
                Text(Yuan.format(amount))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                    .foregroundStyle(amount < 0 ? FolioTheme.warning : .primary)
                    .accessibilityIdentifier(id("amount"))
            }
            if let insight = answer.insight {
                Text(verbatim: insight)
                    .font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(id("insight"))
            }
            Text(answer.summary)
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id("scope"))
        }
        if !answer.rows.isEmpty {
            FolioDivider(inset: 0)
            ForEach(answer.rows.indices, id: \.self) { index in
                let row = answer.rows[index]
                LabeledContent {
                    Text(verbatim: row.value)
                        .fontWeight(.semibold).foregroundStyle(.primary)
                } label: {
                    Text(verbatim: row.label).foregroundStyle(.secondary)
                }
                .font(.subheadline).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(id("row.\(index)"))
            }
        }
        if let note = answer.note {
            Text(note)
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id("basis"))
        }
        if exchange.assisted {
            Label("AI 辨认问题 · 金额在本机计算", systemImage: "sparkles")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityIdentifier(id("assisted"))
        }
        if !answer.evidence.isEmpty || answer.destination != nil {
            VStack(spacing: 1) {
                FolioDivider(inset: 0)
                ForEach(answer.evidence.indices, id: \.self) { index in
                    let item = answer.evidence[index]
                    Button {
                        show(item)
                    } label: {
                        HStack(spacing: 8) {
                            Text("核对明细")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 2)
                            Text(item.title)
                                .multilineTextAlignment(.trailing)
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .foregroundStyle(FolioTheme.accent)
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(id("evidence.\(index)"))
                }
                if let target = answer.destination {
                    AnalysisLink(target.label, to: target.route, id: id("open"))
                }
            }
            .padding(.bottom, -7)
        }
    }
}

extension QuestionAnswer.Destination {
    fileprivate var label: String {
        switch self {
        case .forecast: "查看资金预测"
        case .outlook(let days): "查看 \(days) 天现金流"
        case .plan: "查看资金计划"
        case .budgets: "查看预算"
        case .subscriptions: "查看订阅"
        case .spending: "查看小额消费"
        case .wishlist: "查看心愿单"
        case .wish: "查看心愿"
        case .wishImpact: "查看购买影响"
        case .savingsGoal: "查看储蓄记录"
        case .credit: "查看信用账单"
        case .imports: "查看待确认记录"
        }
    }

    fileprivate var route: LedgerDestination {
        switch self {
        case .forecast: .analysis(.cash)
        case .outlook(let days): .outlook(days)
        case .plan: .plan
        case .budgets: .budgets
        case .subscriptions: .subscriptions
        case .spending: .analysis(.spending)
        case .wishlist: .wishlist
        case .wish(let id): .wish(id)
        case .wishImpact(let id): .wishImpact(id)
        case .savingsGoal(let id): .savingsGoal(id)
        case .credit(let id): .credit(id)
        case .imports: .imports
        }
    }
}
