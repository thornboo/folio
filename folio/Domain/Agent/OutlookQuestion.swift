import Foundation

/// Horizon and subject are resolved entirely on device, never from a suggested intent.
struct OutlookQuestion: Equatable, Sendable {
    private enum Topic: Equatable, Sendable {
        case cash, income, bills, cashGap, budgetGap, pressure, planning
    }

    private let days: Int
    private let topic: Topic

    static func hasHorizon(_ words: String) -> Bool {
        words.contains(/(?:未来|接下来|今后|往后|从今天起)的?[0-9零一二三四五六七八九十百]+天/)
    }

    /// Consume the complete question. An extra account, amount or condition
    /// cannot silently turn into a whole-ledger forecast.
    init?(_ input: String, words: String) {
        let question = words.replacing(/^请?(?:帮我|我想知道|我)?(?:看看|看一下|查一下|分析一下|预测一下|预测)?/, with: "")
        guard !input.contains(where: \.isNewline), !input.contains(/[0-9０-９]\s+[0-9０-９]/),
            let match = question.wholeMatch(
                of: /(规划(?:一下)?)?(?:未来|接下来|今后|往后|从今天起)的?(30|60|90|三十|六十|九十)天内?的?,?(.*?)呢?[?。]?/)
        else { return nil }
        switch match.2 {
        case "30", "三十": days = 30
        case "60", "六十": days = 60
        default: days = 90
        }
        let subject = match.3
        if match.1 != nil {
            guard subject.wholeMatch(of: /(?:资金|现金流?|收支|预算)?/) != nil else { return nil }
            topic = .planning
        } else if subject.wholeMatch(of: /(?:现金流|现金余额|现金流量)(?:预测|如何|怎么样|还有多少|有多少|是多少|情况)?/) != nil {
            topic = .cash
        } else if subject.wholeMatch(of: /(?:预计|计划)?(?:有多少)?(?:固定收入|预计收入|收入计划)(?:有多少|是多少|合计多少)?/) != nil {
            topic = .income
        } else if subject.wholeMatch(of: /(?:有多少)?(?:待付账单|固定支出|待付)(?:有多少|是多少|合计多少)?/) != nil {
            topic = .bills
        } else if subject.wholeMatch(of: /(?:会不会|会|是否)?(?:有没有|有)?(?:现金流?|资金|预算)?缺口(?:吗|有?多大|有?多少|是多少|在哪天|预警|预测)?/)
            != nil
            || subject.wholeMatch(of: /(?:现金|资金|钱)(?:够用吗|够不够用?|够吗|会不足吗)/) != nil
        {
            topic = subject.contains("现金") ? .cashGap : .budgetGap
        } else if subject.wholeMatch(of: /(?:会有|有|有没有)?(?:还款|偿债|还贷)压力(?:吗|大吗|高吗|怎么样|如何|大不大|有多大|会很大吗|分析)?/) != nil {
            topic = .pressure
        } else if subject.wholeMatch(of: /(?:请?帮我)?(?:做(?:一?个)?)?(?:(?:个性化)?资金(?:计划|规划)(?:建议)?|规划一下)/) != nil
            || subject.wholeMatch(of: /(?:我|钱|资金|现金流?|预算|收支)?(?:该|应该)?(?:怎么|如何)(?:规划|安排|分配)(?:资金|现金流?|预算|收支)?/) != nil
        {
            topic = .planning
        } else {
            return nil
        }
    }

    func answer(in snapshot: LedgerSnapshot) throws -> QuestionAnswer {
        guard !snapshot.accounts.isEmpty else { throw QuestionClarification("请先添加现金账户，再查看资金预测。") }
        let outlook = try CashOutlook(snapshot: snapshot, days: days)
        let interval = "\(snapshot.plan.window.today) 至 \(outlook.endOn)"
        let title: String
        let amount: Int64
        var summary = interval
        var rows: [QuestionAnswer.Row] = []
        switch topic {
        case .cash, .planning:
            title = topic == .cash ? "预计期末现金" : "扣除预留后预计剩余"
            amount = topic == .cash ? outlook.closingCashFen : outlook.remainingFen
            rows = [
                .init("期初现金", Yuan.format(outlook.openingCashFen)),
                .init("预计固定收入", Yuan.format(outlook.regularIncomeFen)),
                .init("待付账单", Yuan.format(outlook.billsFen)),
                .init("应还款", Yuan.format(outlook.repaymentsFen)),
            ]
            if let living = outlook.livingCostFen { rows.append(.init("生活费", Yuan.format(living))) }
            if topic == .planning { rows.append(.init("期末仍需预留", Yuan.format(outlook.protectedFen))) }
            if outlook.totalIncomeFen > 0 {
                rows.append(.init("若收入都延后，期末现金", Yuan.format(outlook.closingWithoutReceiptsFen)))
            }
            if let day = outlook.firstCashGapDay {
                summary += "，\(day) 首次出现现金缺口，期间最多差 \(Yuan.format(outlook.cashGapFen))。"
            } else if let day = outlook.firstBudgetGapDay {
                summary += "，\(day) 首次出现预算缺口，期间最多差 \(Yuan.format(outlook.budgetGapFen))。"
            }
        case .income:
            title = "预计固定收入"
            amount = outlook.regularIncomeFen
            rows.append(.init("另有浮动收入计划", Yuan.format(outlook.variableIncomeFen)))
        case .bills:
            title = "待付账单"
            amount = outlook.billsFen
            summary += "，含逾期未付。还款另列。"
            rows.append(.init("另有应还款", Yuan.format(outlook.repaymentsFen)))
        case .cashGap, .budgetGap:
            let cash = topic == .cashGap
            title = cash ? "最大现金缺口" : "最大预算缺口"
            amount = cash ? outlook.cashGapFen : outlook.budgetGapFen
            let first = cash ? outlook.firstCashGapDay : outlook.firstBudgetGapDay
            summary += first.map { "，\($0) 首次出现缺口。" } ?? "，预计没有缺口。"
            if !cash { rows.append(.init("最大现金缺口", Yuan.format(outlook.cashGapFen))) }
            rows.append(.init("期末预计现金", Yuan.format(outlook.closingCashFen)))
        case .pressure:
            title = "预计应还款"
            amount = outlook.repaymentsFen
            if amount == 0 {
                summary += "，暂无已登记的到期还款。"
            } else if outlook.pressureHigh {
                summary += "，预计还款压力较大。"
            } else if outlook.repaymentRatio != nil {
                summary += "，预计固定收入可以覆盖应还款。"
            } else {
                summary += "，缺少预计固定收入，无法按收入判断还款压力。"
            }
            rows.append(.init("占预计固定收入", outlook.repaymentRatio.map { "\($0)%" } ?? "无预计固定收入，无法计算"))
            if let start = outlook.peakStart, let end = outlook.peakEnd {
                rows.append(.init("还款高峰", "\(start) 至 \(end)"))
                rows.append(.init("高峰期应还款", Yuan.format(outlook.peakRepaymentFen)))
            }
        }
        var note = "同日先扣款再收款。仅计预计固定收入，到账前不增加当前可支配金额。"
        if topic == .budgetGap { note += "预算缺口已包含现金缺口。" }
        if outlook.unconfirmedIncomeCount > 0 { note += "另有 \(outlook.unconfirmedIncomeCount) 笔收入待核对，未计入。" }
        if outlook.livingCostFen == nil { note += "尚未计入生活费。" }
        return QuestionAnswer(
            title: "未来 \(days) 天 · \(title)", amountFen: amount, summary: summary, rows: rows, note: note,
            destination: .outlook(days),
            insight: outlook.guidance.isEmpty ? nil : outlook.guidance.prefix(3).joined(separator: "\n"))
    }
}
