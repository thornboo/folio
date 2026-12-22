import Foundation

extension FinancialSignal {
    var page: FinancialPage {
        switch self {
        case .cashGap, .payerGap, .reserveGap, .livingGap, .outlookGap, .repaymentPressure: .cash
        case .budgetPace, .budgetAdjustment: .cash
        case .spendingRise, .repeatedSmall: .spending
        case .wishGap: .wishes
        }
    }

    var title: String {
        switch self {
        case .cashGap: "现金预计不足"
        case .payerGap: "扣款账户余额不足"
        case .reserveGap: "预计需要动用预留"
        case .livingGap: "生活费预计不足"
        case .outlookGap: "未来 90 天有资金缺口"
        case .repaymentPressure: "未来 90 天还款压力较大"
        case .budgetPace: "消费偏快或已达预算"
        case .budgetAdjustment: "本期有预算调整建议"
        case .spendingRise: "小额消费增加"
        case .repeatedSmall: "多次小额消费"
        case .wishGap: "购买心愿会增加缺口"
        }
    }

    var action: String {
        switch self {
        case .cashGap: "核对账户余额和冻结金额，再确认本期待付款里有没有已付的项目。"
        case .payerGap: "核对扣款账户和日期。转入资金前，先看其他账户是否也有待付款。"
        case .reserveGap: "查看应急金、储蓄和心愿预留，确认哪些安排可以调整。"
        case .livingGap: "对照日均可支配金额和生活费设置，检查本期还有哪些开销。"
        case .outlookGap: "查看首次短缺日期，核对预计收入和到期款项。"
        case .repaymentPressure: "查看还款最集中的时段和扣款账户，核对还款日之前能到账的收入。"
        case .budgetPace: "打开预算详情，核对支出进度和其中的小额消费。"
        case .budgetAdjustment: "在预算管理中核对已到账收入、还款和建议额度，确认后仅本期生效。"
        case .spendingRise: "对比两期入账范围，再查看本期占比最高的分类。"
        case .repeatedSmall: "打开同名消费明细，核实每笔付款及相应退款。"
        case .wishGap: "先用实际价格和付款方式试算，再决定是否调整购买时间。"
        }
    }
}

extension FinancialAnalysis {
    func headline(for signal: FinancialSignal) -> String? {
        func start(_ date: String) -> String {
            if date == key.day { return "今天" }
            return date.prefix(4) == key.day.prefix(4) ? String(date.suffix(5)) : date
        }
        switch signal {
        case .cashGap:
            guard let forecast, let day = forecast.firstCashGapDay else { return nil }
            return "\(start(day))起现金不足 · 本期差 \(Yuan.format(forecast.cashGapFen))"
        case .livingGap:
            guard let forecast, let day = forecast.firstBudgetGapDay else { return nil }
            return "\(start(day))起生活费不足 · 差 \(Yuan.format(forecast.budgetGapFen))"
        case .outlookGap:
            guard let outlook, let day = outlook.firstCashGapDay ?? outlook.firstBudgetGapDay else { return nil }
            let cash = outlook.firstCashGapDay != nil
            let amount = cash ? outlook.cashGapFen : outlook.budgetGapFen
            return "\(start(day))预计\(cash ? "现金" : "预算")不足 · 90 天内最多差 \(Yuan.format(amount))"
        case .repaymentPressure:
            guard let outlook else { return nil }
            return "未来 90 天还款压力较大 · 应还 \(Yuan.format(outlook.repaymentsFen))"
        case .wishGap:
            guard let purchase, let impact = purchase.impact else { return nil }
            let amount = impact.additionalCashGapFen > 0 ? impact.additionalCashGapFen : impact.additionalGapFen
            return "买「\(purchase.wish.draft.name)」会新增 \(Yuan.format(amount)) 缺口"
        default: return evidence(for: signal)
        }
    }

    func evidence(for signal: FinancialSignal) -> String? {
        switch signal {
        case .cashGap:
            guard let forecast, let day = forecast.firstCashGapDay else { return nil }
            return "\(day) 起现金不足，本期累计差 \(Yuan.format(forecast.cashGapFen))"
        case .payerGap:
            guard let gap = payerGaps.first else { return nil }
            return "\(gap.name) · \(max(key.day, gap.firstShortDay)) 起预计不足，本期差 \(Yuan.format(gap.amountFen))"
        case .reserveGap:
            guard let forecast else { return nil }
            return "付清本期待付款后，预留还差 \(Yuan.format(-forecast.discretionaryFen))"
        case .livingGap:
            guard let forecast, let day = forecast.firstBudgetGapDay else { return nil }
            return "\(day) 起生活费不足，本期差 \(Yuan.format(forecast.budgetGapFen))"
        case .outlookGap:
            guard let outlook, let day = outlook.firstCashGapDay ?? outlook.firstBudgetGapDay else { return nil }
            let cash = outlook.firstCashGapDay != nil
            let amount = cash ? outlook.cashGapFen : outlook.budgetGapFen
            return "\(day) 首次出现\(cash ? "现金" : "预算")缺口，未来 90 天最多差 \(Yuan.format(amount))。"
        case .repaymentPressure:
            guard let outlook else { return nil }
            let ratio = outlook.repaymentRatio.map { "占同期预计固定收入的 \($0)%" } ?? "需核对还款日的可用现金"
            return "未来 90 天还款压力较大，应还 \(Yuan.format(outlook.repaymentsFen))，\(ratio)。"
        case .budgetPace:
            guard let item = budgetReview?.alerts.first, let warning = item.warningText else { return nil }
            return "\(item.title) · \(warning)"
        case .budgetAdjustment:
            guard let change = budgetReview?.adjustments.first else { return nil }
            return "\(change.title) · 本期建议从 \(Yuan.format(change.currentFen)) 调至 \(Yuan.format(change.proposedFen))"
        case .spendingRise:
            guard let spending else { return nil }
            return "近 30 天 \(spending.current.entries.count) 笔，比前 30 天多 \(Yuan.format(spending.deltaFen))"
        case .repeatedSmall:
            guard let group = spending?.frequentGroup else { return nil }
            return "\(group.id) · \(group.entries.count) 笔，共 \(Yuan.format(group.totalFen))"
        case .wishGap:
            guard let purchase, let impact = purchase.impact else { return nil }
            let increase = impact.additionalCashGapFen > 0 ? impact.additionalCashGapFen : impact.additionalGapFen
            let kind = impact.additionalCashGapFen > 0 ? "现金" : "预算"
            return "按目标价用现金买「\(purchase.wish.draft.name)」，会新增\(kind)缺口 \(Yuan.format(increase))"
        }
    }
}
