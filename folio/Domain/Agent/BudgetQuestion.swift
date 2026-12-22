import Foundation

/// Local selectors are never exposed as model intents. Resolve a name only
/// against the current review, and never combine overlapping budget scopes.
enum BudgetQuestion: Equatable, Sendable {
    case remaining(String?)
    case overspent(String?)
    case advice(String?)
    case renewals(Int)

    static func localOnly(_ words: String) -> Bool {
        words.contains(/预算|订阅|续费/)
            || (words.contains(/小额|小钱|小笔|零碎|零散|小开销/) && words.contains(/(?:30|60|90|三十|六十|九十)天/))
    }

    init?(_ words: String) {
        let question = words.replacing(/^请?(?:帮我)?(?:看看|看一下|查一下|查查)?(?:我的|我)?/, with: "")
            .replacing(/(?:呢|吗)?[?。]?$/, with: "")
        if let match = question.wholeMatch(
            of: /(?:近期|最近|(?:未来|接下来)(30|60|90)天内?)?有?哪些订阅(?:近期|即将|需要|要|将要|会)?续费/)
        {
            self = .renewals(match.1.flatMap { Int($0) } ?? 30)
            return
        }
        guard let match = question.wholeMatch(of: /(.*)预算(.*)/) else { return nil }
        let prefix = String(match.1).replacing(/的$/, with: "")
        let name: String?
        if prefix.wholeMatch(of: /(?:「.+」|“.+”|".+"|『.+』)/) != nil {
            name = String(prefix.dropFirst().dropLast())
        } else {
            name = ["", "哪些", "各项", "全部", "所有", "各个", "多个"].contains(prefix) ? nil : prefix
        }
        switch match.2 {
        case "还剩多少", "还剩多少钱", "剩余多少", "还有多少", "还能花多少", "余额", "进度", "用得怎么样":
            self = .remaining(name)
        case "超支", "超支了", "超了", "已经超支", "已经超支了", "超支多少":
            self = .overspent(name)
        case "怎么调整", "该怎么调整", "应该怎么调整", "如何调整", "调整建议", "有什么建议":
            self = .advice(name)
        default: return nil
        }
    }

    func answer(in snapshot: LedgerSnapshot) throws -> QuestionAnswer {
        switch self {
        case .renewals(let days): return try subscriptions(in: snapshot, days: days)
        case .remaining(let name), .overspent(let name):
            let budgets = try selected(BudgetReview(snapshot: snapshot).active, name: name)
            guard !budgets.isEmpty else {
                return QuestionAnswer(title: "暂无生效预算", summary: "可以在预算页查看或设置预算。", destination: .budgets)
            }
            let over = self == .overspent(name)
            let items = over ? budgets.filter { $0.remainingFen < 0 } : budgets
            if !over, budgets.count == 1, let item = budgets.first {
                return QuestionAnswer(
                    title: "\(item.title) · 剩余预算", amountFen: item.remainingFen,
                    summary: "已用 \(Yuan.format(item.spentFen))，预算 \(Yuan.format(item.limitFen))。",
                    note: "\(item.period.start) 至 \(item.period.end)",
                    destination: .budgets, insight: item.warningText)
            }
            let rows = items.map { item in
                let amount = item.remainingFen
                let value = amount < 0 ? "超支 \(Yuan.format(-amount))" : "剩余 \(Yuan.format(amount))"
                return QuestionAnswer.Row(item.title, value)
            }
            return QuestionAnswer(
                title: over ? "已超支预算" : "剩余预算",
                summary: rows.isEmpty ? "所查预算均未超支。" : "共 \(rows.count) 项，按各自的预算周期计算。",
                rows: rows, note: budgets.count > 1 ? "预算范围可能重叠，各项金额不相加。" : nil, destination: .budgets)
        case .advice(let name):
            let review = try BudgetReview(snapshot: snapshot)
            let ids = Set(try selected(review.active, name: name).map(\.id))
            var rows = review.adjustments.filter { ids.contains($0.id) }.map { change in
                let value = "\(Yuan.format(change.currentFen)) → \(Yuan.format(change.proposedFen))"
                return QuestionAnswer.Row("\(change.title)\n\(change.reason)", value)
            }
            if name == nil {
                rows += review.suggestions.map {
                    .init("可新增「\($0.title)」\n\($0.reason)", Yuan.format($0.amountFen))
                }
            }
            return QuestionAnswer(
                title: "预算调整建议", summary: rows.isEmpty ? "目前没有足够依据建议调整。" : "根据本机账本逐项估算，未更改预算。",
                rows: rows, destination: .budgets)
        }
    }

    private func selected(_ active: [BudgetProgress], name: String?) throws -> [BudgetProgress] {
        guard let name else { return active }
        let matching = active.filter { item in
            if name == "总" { return item.scope.isTotal }
            return [item.title, item.scope.title].contains { label in
                let title = QuestionTerms.normalized(label)
                return title == name || title == name + "预算"
            }
        }
        guard matching.count == 1 else {
            throw QuestionClarification("没有找到唯一的生效预算。请按预算页显示的完整周期和名称查询。")
        }
        return matching
    }

    private func subscriptions(in snapshot: LedgerSnapshot, days: Int) throws -> QuestionAnswer {
        guard let window = PlanningWindow(today: snapshot.plan.window.today, cadence: .rolling, rollingDays: days)
        else { throw QuestionClarification("无法确认续费日期，请核对资金计划。") }
        let bills = snapshot.activeSubscriptions.compactMap { subscription -> (Subscription, PlannedBill)? in
            guard let bill = subscription.nextBill, window.includes(bill.dueOn) else { return nil }
            return (subscription, bill)
        }.sorted { $0.1.dueOn < $1.1.dueOn }
        let rows = bills.map { subscription, bill in
            let mode = subscription.autoRenew ? "自动续费" : "手动续费"
            let status = bill.dueOn < window.today ? "逾期待核对 · \(mode)" : mode
            return QuestionAnswer.Row(
                "\(subscription.name) · \(bill.dueOn)", "\(Yuan.format(bill.amountFen)) · \(status)")
        }
        return QuestionAnswer(
            title: "近期订阅续费", summary: "从今天起 \(days) 天内及已逾期，共 \(rows.count) 项待核对。",
            rows: rows, note: "每项只列下一笔待付账单，未发起任何扣款。", destination: .subscriptions)
    }
}
