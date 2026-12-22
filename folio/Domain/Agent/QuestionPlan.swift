import Foundation

/// Current balances and plans come from one ledger read. Never replay journals to infer a balance.
enum QuestionPlan {
    private typealias Row = QuestionAnswer.Row
    private typealias Deadline = (day: String, amount: Int64, estimated: Bool, name: String)

    static func answer(_ query: LedgerQuestion, in snapshot: LedgerSnapshot) throws -> QuestionAnswer {
        let filter = query.filter
        let byAccount = query.intent == .balance || query.intent == .debt
        let accountScope = QuestionFilter(accountID: filter.accountID, accountKind: filter.accountKind)
        guard query.period == nil, query.comparison == nil,
            query.wishID == nil || query.intent == .wishes, query.savingsID == nil || query.intent == .savings,
            filter.accountID == nil || filter.accountKind == nil,
            filter == (byAccount ? accountScope : .init())
        else { throw QuestionClarification("请单独查询当前余额、欠款或资金计划，暂不支持这些筛选条件。") }

        do {
            let measure = query.measure
            if query.intent == .available, case .outlook(let outlook) = measure {
                return try outlook.answer(in: snapshot)
            }
            if query.intent == .available, case .budget(let budget) = measure {
                return try budget.answer(in: snapshot)
            }
            switch query.intent {
            case .balance where measure == .total: return try balance(filter, in: snapshot)
            case .available where [.total, .daily, .gap].contains(measure): return try available(snapshot.plan, measure)
            case .available where measure == .daysToPayday:
                let window = snapshot.plan.window
                guard window.usesPayday else {
                    return QuestionAnswer(
                        title: "尚无下次发薪日", summary: "资金计划目前按未来 \(window.days) 天滚动计算，无法推算发薪日期。", destination: .plan)
                }
                return QuestionAnswer(
                    title: "距离下次发薪还有 \(window.days) 天", summary: "按资金计划，下次发薪日是 \(window.endExclusive)。",
                    note: "从 \(window.today) 算起，含今天，不含发薪当天。", destination: .plan)
            case .due where [.total, .todayDue, .nextDue, .overdue, .dueThisMonth].contains(measure):
                return try due(snapshot.plan, measure)
            case .debt: return try debt(query, in: snapshot)
            case .savings where [.total, .monthlySaved, .remaining].contains(measure):
                return try savings(query.savingsID, measure, in: snapshot)
            case .wishes where measure == .total || measure == .remaining || measure.simulatesPurchase:
                return try wishes(query.wishID, measure, in: snapshot)
            case .pending where measure == .total: return pending(snapshot)
            default: throw QuestionClarification("暂不支持这种查询方式，请指定要查看的余额、欠款或资金计划。")
            }
        } catch let clarification as QuestionClarification {
            throw clarification
        } catch {
            throw QuestionClarification("账本金额或还款计划暂时无法核对，请检查账户和资金计划。")
        }
    }

    private static func groupName(_ kind: AccountKind?, fallback: String) -> String {
        switch kind {
        case .bank: "银行卡"
        case .wallet: "数字钱包"
        case .cash: "现金"
        case .cashFund: "余额类资金"
        case .creditCard: "信用卡"
        case .payLater: "先用后付"
        default: fallback
        }
    }

    private static func balance(_ filter: QuestionFilter, in snapshot: LedgerSnapshot) throws -> QuestionAnswer {
        let accounts = snapshot.accounts.filter {
            $0.kind.canIncludeInCash && (filter.accountID == nil || filter.accountID == $0.id)
                && (filter.accountKind == nil || filter.accountKind == $0.kind)
        }
        guard let first = accounts.first else {
            throw QuestionClarification("没有找到对应的现金账户。信用卡和花呗请查询欠款。")
        }
        // A negative account must reduce the total. availableToPayFen clamps each card to zero.
        var total: Int64 = 0
        var rows: [Row] = []
        for account in accounts {
            let (net, underflow) = account.balanceFen.subtractingReportingOverflow(account.heldFen)
            let (sum, overflow) = total.addingReportingOverflow(net)
            guard account.heldFen >= 0, !underflow, !overflow else { throw LedgerError.invalidAmount }
            total = sum
            if rows.count < 5 { rows.append(Row(account.name, Yuan.format(net))) }
        }
        if filter == QuestionFilter(), snapshot.cashFen != total {
            throw QuestionClarification("还不能确定现金总额，请核对各账户的期初余额。")
        }
        let scope = accounts.count == 1 ? first.name : groupName(filter.accountKind, fallback: "全部现金账户")
        if accounts.count == 1 {
            rows =
                first.heldFen > 0
                ? [Row("账面余额", Yuan.format(first.balanceFen)), Row("冻结金额", Yuan.format(first.heldFen))] : []
        }
        let limit = accounts.count > 5 ? "明细只列前 5 个账户。" : ""
        return QuestionAnswer(
            title: "\(scope) · 可用余额", amountFen: total,
            summary: "截至 \(snapshot.plan.window.today)，账本中 \(accounts.count) 个账户的余额已扣除冻结金额。",
            rows: rows, note: "含已预留的资金，尚未扣除待付账单。" + limit, destination: .plan)
    }

    private static func horizon(_ window: PlanningWindow) -> String {
        if window.usesPayday { return "从 \(window.today) 到 \(window.endExclusive) 发薪前，共 \(window.days) 天" }
        return "未设置有效发薪日，按 \(window.today) 起的 \(window.days) 天计算"
    }

    private static func available(_ plan: CashPlan, _ measure: QuestionMeasure) throws -> QuestionAnswer {
        guard let forecast = try? CashForecast(plan: plan) else {
            throw QuestionClarification("暂时无法预测可支配金额，请先核对现金账户和还款计划。")
        }
        let title: String
        let amount: Int64
        var rows: [Row] = []
        if measure == .gap {
            title = "本期预算缺口"
            amount = forecast.budgetGapFen
            rows.append(Row("其中现金缺口", Yuan.format(forecast.cashGapFen)))
        } else if measure == .daily {
            title = "日均可用"
            amount = forecast.dailyFen
            rows.append(Row("本期可支配金额", Yuan.format(forecast.discretionaryFen)))
        } else {
            title = "本期可支配金额"
            amount = forecast.discretionaryFen
            rows.append(Row("日均可用", Yuan.format(forecast.dailyFen)))
        }
        if forecast.livingCostFen != nil {
            rows.append(Row("留足生活费后", Yuan.format(forecast.remainingFen)))
        }
        if let day = forecast.firstBudgetGapDay {
            rows.append(
                measure == .gap
                    ? Row("预算首次不足", day) : Row("预算从 \(day) 起不足", "本期差 \(Yuan.format(forecast.budgetGapFen))"))
        }
        if let day = forecast.firstCashGapDay {
            rows.append(
                measure == .gap
                    ? Row("现金首次不足", day) : Row("其中现金从 \(day) 起不足", "本期差 \(Yuan.format(forecast.cashGapFen))"))
        }
        if !plan.gaps.isEmpty { rows.append(Row("扣款账户余额不足", "\(plan.gaps.count) 个")) }
        let note = forecast.livingCostFen.map { "剩余基本生活费为 \(Yuan.format($0))。" } ?? "未设置基本生活费。"
        let charges = "待付及还款 \(Yuan.format(forecast.committedFen))，预留 \(Yuan.format(forecast.protectedFen))"
        return QuestionAnswer(
            title: title, amountFen: amount,
            summary: "\(horizon(plan.window))。资金计划已扣除\(charges)。",
            rows: rows, note: note + "不计未来收入。", destination: .forecast)
    }

    /// Keep original dates for arrears. Group all accounts on the next due date together.
    private static func deadlines(_ items: [Deadline], today: String) throws -> [Row] {
        guard items.allSatisfy({ $0.amount > 0 && CreditCycle.date($0.day, timeZone: .gmt) != nil }) else {
            throw PlanningError.missingSchedule
        }
        var rows: [Row] = []
        for overdue in [true, false] {
            guard let date = items.lazy.map(\.day).filter({ ($0 < today) == overdue }).min() else { continue }
            let sameDay = items.filter { $0.day == date }
            let total = try sameDay.reduce(Int64.zero) { try sumFen($0, $1.amount) }
            let label = overdue ? "最早未付到期日" : "下次到期"
            let estimate = sameDay.contains(where: { $0.estimated }) ? "（含预计）" : ""
            rows.append(Row("\(label) · \(date)", Yuan.format(total) + estimate))
        }
        return rows
    }

    private static func dated(
        _ measure: QuestionMeasure, items: [Deadline], window: PlanningWindow,
        scope: String, destination: QuestionAnswer.Destination
    ) throws -> QuestionAnswer {
        let today = window.today
        let title: String
        let period: String
        let selected: [Deadline]
        switch measure {
        case .todayDue:
            title = "今天到期"
            period = today
            selected = items.filter { $0.day == today }
        case .dueThisMonth:
            title = "本月到期未付"
            period = "\(today.prefix(7))，含本月内已到期的未付款"
            selected = items.filter { $0.day.prefix(7) == today.prefix(7) }
        case .nextDue:
            title = "下次到期"
            guard let next = items.lazy.map(\.day).filter({ $0 >= today }).min() else {
                return QuestionAnswer(
                    title: "\(scope) · \(title)", summary: "截至 \(today)，没有今天或之后到期的款项。",
                    rows: try deadlines(items, today: today), destination: destination)
            }
            period = next
            selected = items.filter { $0.day == next }
        case .overdue:
            selected = items.filter { $0.day < today }
            title = selected.contains(where: { $0.estimated }) ? "已过还款日（含预计）" : "逾期未付"
            period = "到期日在 \(today) 之前"
        case .dueThisWindow:
            title = "本期应还"
            period = horizon(window) + "，含逾期未还"
            selected = items.filter { window.includes($0.day) }
        default: throw QuestionClarification("请指定今天到期、下次到期或逾期未付的款项。")
        }
        let amount = try selected.reduce(Int64.zero) { try sumFen($0, $1.amount) }
        let rows = selected.sorted { ($0.day, $0.name) < ($1.day, $1.name) }.prefix(5).map {
            Row("\($0.day) · \($0.name)", Yuan.format($0.amount) + ($0.estimated ? "（预计）" : ""))
        }
        let estimate = selected.contains(where: { $0.estimated }) ? "含按账期估算的未出账还款。" : ""
        let limit = selected.count > 5 ? "只列最早 5 笔。" : ""
        return QuestionAnswer(
            title: "\(scope) · \(title)", amountFen: amount,
            summary: "\(period)，共 \(selected.count) 笔。\(estimate)\(limit)",
            rows: rows, destination: destination)
    }

    private static func deadline(_ payment: CreditDue) -> Deadline {
        // A contract name may identify a private counterparty.
        (payment.dueOn, payment.amountFen, payment.estimated, payment.planID == nil ? payment.name : "分期或借款")
    }

    private static func due(_ plan: CashPlan, _ measure: QuestionMeasure) throws -> QuestionAnswer {
        guard plan.issue == nil else { throw QuestionClarification("待付清单不完整，请先检查资金计划和还款日期。") }
        let items: [Deadline] =
            plan.bills.map { ($0.dueOn, $0.amountFen, false, $0.name) }
            + plan.payments.map(deadline)
        let current = items.filter { plan.window.includes($0.day) }
        let total = try current.reduce(Int64.zero) { try sumFen($0, $1.amount) }
        if let projection = plan.projection, try sumFen(plan.fixedPaymentsFen, projection.dueFen) != total {
            throw PlanningError.inconsistentDebt
        }
        var rows = try deadlines(items, today: plan.window.today)
        if measure != .total {
            return try dated(measure, items: items, window: plan.window, scope: "资金计划", destination: .plan)
        }
        rows.append(Row("本期待付账单", Yuan.format(plan.fixedPaymentsFen)))
        rows.append(Row("本期还款", Yuan.format(total - plan.fixedPaymentsFen)))
        let estimate = plan.hasEstimates ? "未出账还款按账期估算。" : ""
        return QuestionAnswer(
            title: "本期待付合计", amountFen: total,
            summary: "\(horizon(plan.window))，资金计划有 \(current.count) 笔待付及还款。",
            rows: rows, note: "合计包含逾期未付，期外款项只提示日期和金额。" + estimate, destination: .plan)
    }

    private static func debt(_ query: LedgerQuestion, in snapshot: LedgerSnapshot) throws -> QuestionAnswer {
        let filter = query.filter
        let measure = query.measure
        let plan = snapshot.plan
        if filter.financingKind == .lend {
            guard measure == .total, !query.creditDebtOnly, let principal = snapshot.receivableFen,
                snapshot.financingPlans.contains(where: { $0.kind.isReceivable })
            else { throw QuestionClarification("请核对借出记录，当前可查询尚未收回的本金。") }
            return QuestionAnswer(
                title: "个人借出 · 未收回本金", amountFen: principal,
                summary: "截至 \(plan.window.today)，未收回本金不计入可用现金，利息和手续费到账后才计入收入。",
                destination: .plan)
        }
        let cards = snapshot.creditAccounts.filter {
            (filter.accountID == nil || filter.accountID == $0.id)
                && (filter.accountKind == nil || filter.accountKind == $0.kind)
        }
        let cardIDs = Set(cards.map(\.id))
        let creditOnly = query.creditDebtOnly || measure == .billed || measure == .unbilled
        let loans = snapshot.financingPlans.filter {
            !$0.kind.isCredit && !$0.kind.isReceivable && !creditOnly
                && (filter == QuestionFilter() || filter.financingKind == $0.kind)
        }
        guard !cards.isEmpty || !loans.isEmpty else { throw QuestionClarification("找不到对应的信用账户或借款，请检查查询范围。") }
        // Card principal already includes any purchases converted to installments.
        let credit = try cards.reduce(Int64.zero) { try sumFen($0, $1.outstandingFen) }
        let installment = try cards.reduce(Int64.zero) { try sumFen($0, $1.installmentFen) }
        let unbilled = try cards.reduce(Int64.zero) { try sumFen($0, $1.unbilledFen) }
        guard try sumFen(unbilled, installment) <= credit else { throw LedgerError.inconsistentData }
        let billed = credit - unbilled - installment
        let borrowed = try loans.reduce(Int64.zero) { try sumFen($0, $1.remainingPrincipalFen) }
        let outstanding = try sumFen(credit, borrowed)
        let contracts = loans + snapshot.financingPlans.filter { $0.kind.isCredit && cardIDs.contains($0.accountID) }
        let charges = try contracts.reduce(Int64.zero) { try sumFen($0, $1.remainingInterestFen, $1.remainingFeeFen) }
        let undated = try loans.filter { $0.nextPeriod?.dueOn == nil }.reduce(Int64.zero) {
            try sumFen($0, $1.remainingFen)
        }
        let ids = cardIDs.union(loans.map(\.accountID))
        let items = plan.payments.filter { ids.contains($0.creditID) }.map(deadline)
        let scheduled = try items.reduce(Int64.zero) { try sumFen($0, $1.amount) }
        let known = try sumFen(scheduled, undated) == sumFen(outstanding, charges) && plan.issue == nil
        var rows = try deadlines(items, today: plan.window.today)
        let single = cards.count == 1 && loans.isEmpty ? cards.first : nil
        let scope =
            single?.name ?? filter.financingKind?.title
            ?? groupName(filter.accountKind, fallback: loans.isEmpty ? "信用账户" : "全部欠款")
        let destination: QuestionAnswer.Destination = single.map { .credit($0.id) } ?? .plan
        let undatedNote = undated > 0 ? "未约定还款日的 \(Yuan.format(undated)) 不计入到期金额。" : ""
        var figures: [(measure: QuestionMeasure, label: String, amount: Int64)] = [(.total, "未还本金", outstanding)]
        if !cards.isEmpty {
            figures += [(.billed, "已出账未还", billed), (.unbilled, "未出账", unbilled)]
        }
        guard let primary = figures.first(where: { $0.measure == measure }) else {
            guard known else { throw QuestionClarification("还款日期或金额不完整，请先核对还款计划。") }
            var answer = try dated(measure, items: items, window: plan.window, scope: scope, destination: destination)
            if undated > 0 { answer.note = undatedNote }
            return answer
        }
        if !known { rows.removeAll() }
        rows += figures.filter { $0.measure != measure }.map { Row($0.label, Yuan.format($0.amount)) }
        if installment > 0 { rows.append(Row("信用分期本金", Yuan.format(installment))) }
        if !loans.isEmpty && !cards.isEmpty { rows.append(Row("贷款及个人借入本金", Yuan.format(borrowed))) }
        if charges > 0 { rows.append(Row("待付利息及手续费", Yuan.format(charges))) }
        let note = known ? (unbilled > 0 ? "未出账部分按当前账期估算还款日。" : "") : "请核对还款计划，暂时无法确认到期金额。"
        return QuestionAnswer(
            title: "\(scope) · \(primary.label)", amountFen: primary.amount,
            summary: "截至 \(plan.window.today)，已扣除已还款项。待付利息和手续费单列，到期金额含息费。",
            rows: rows, note: cleaned(note + undatedNote), destination: destination)
    }

    private static func savings(
        _ id: String?, _ measure: QuestionMeasure, in snapshot: LedgerSnapshot
    ) throws -> QuestionAnswer {
        let book = snapshot.savings
        let today = snapshot.plan.window.today
        let note = "原卡预留转存到储蓄卡后，已关联部分只算一次。"
        let monthly = measure == .monthlySaved
        guard let id else {
            guard measure != .remaining else { throw QuestionClarification("请指定要查询的储蓄目标名称。") }
            var rows = [
                monthly ? Row("储蓄预留合计", Yuan.format(book.totalFen)) : Row("本月净存入", Yuan.format(book.monthlyNetFen))
            ]
            rows += book.goals.prefix(4).map {
                Row($0.draft.name, Yuan.format(monthly ? $0.monthlyNetFen : $0.reservedFen))
            }
            let limit = book.goals.count > 4 ? "明细只列前 4 个目标。" : ""
            return QuestionAnswer(
                title: monthly ? "本月净存入" : "储蓄预留合计", amountFen: monthly ? book.monthlyNetFen : book.totalFen,
                summary: "截至 \(today)，共 \(book.goals.count) 个储蓄目标。",
                rows: rows, note: note + limit, destination: .plan)
        }
        guard let goal = book.goals.first(where: { $0.id == id }) else {
            throw QuestionClarification("找不到这个储蓄目标，请检查目标名称。")
        }
        var title = monthly ? "本月净存入" : "已存"
        var amount = monthly ? goal.monthlyNetFen : goal.reservedFen
        var rows: [Row] = []
        if measure != .total { rows.append(Row("已存", Yuan.format(goal.reservedFen))) }
        if !monthly { rows.append(Row("本月净存入", Yuan.format(goal.monthlyNetFen))) }
        if let target = goal.draft.targetFen {
            guard goal.reservedFen >= 0, target >= goal.reservedFen else {
                throw SavingsError.overTarget
            }
            rows.append(Row("目标金额", Yuan.format(target)))
            if measure == .remaining {
                title = "距目标还差"
                amount = target - goal.reservedFen
            } else {
                rows.append(Row("距目标还差", Yuan.format(target - goal.reservedFen)))
            }
        } else if measure == .remaining {
            throw QuestionClarification("这个储蓄目标还没设置目标金额，暂时无法计算还差多少。")
        }
        if let day = goal.draft.targetDay { rows.append(Row("目标日期", day)) }
        return QuestionAnswer(
            title: "\(goal.draft.name) · \(title)", amountFen: amount,
            summary: "截至 \(today) 的储蓄记录，已扣除取出金额。", rows: rows, note: note, destination: .savingsGoal(id))
    }

    private static func wishes(
        _ id: String?, _ measure: QuestionMeasure, in snapshot: LedgerSnapshot
    ) throws -> QuestionAnswer {
        let today = snapshot.plan.window.today
        guard let id else {
            guard measure == .total else { throw QuestionClarification("请指定要查询的心愿名称。") }
            let open = snapshot.wishes.filter { $0.status.isOpen }.sorted(by: Wish.ordered)
            let total = try open.reduce(Int64.zero) { try sumFen($0, $1.reservedFen) }
            let limit = open.count > 5 ? "明细按优先级列前 5 个。" : ""
            return QuestionAnswer(
                title: "心愿已攒合计", amountFen: total, summary: "截至 \(today)，心愿单有 \(open.count) 个未完成心愿。",
                rows: open.prefix(5).map { Row($0.draft.name, Yuan.format($0.reservedFen)) },
                note: "包含已暂停心愿的预留，不含已完成或取消的心愿。" + limit, destination: .wishlist)
        }
        guard let wish = snapshot.wishes.first(where: { $0.id == id }) else {
            throw QuestionClarification("找不到这个心愿，请检查心愿名称。")
        }
        let price = Row("目标价", Yuan.format(wish.draft.targetFen))
        guard wish.status.isOpen, wish.purchaseID == nil else {
            guard measure == .total else { throw QuestionClarification("请指定一个尚未完成的心愿。") }
            let status = wish.status == .cancelled ? "已取消" : "已完成"
            return QuestionAnswer(
                title: wish.draft.name, summary: "截至 \(today)，这个心愿\(status)。", rows: [price], destination: .wish(id))
        }
        guard wish.reservedFen >= 0, wish.draft.targetFen >= wish.reservedFen else { throw WishError.overTarget }
        let remaining = measure == .remaining
        let progress = remaining ? Row("已攒", Yuan.format(wish.reservedFen)) : Row("还需攒", Yuan.format(wish.remainingFen))
        var answer = QuestionAnswer(
            title: "\(wish.draft.name) · \(remaining ? "还需攒" : "已攒")",
            amountFen: remaining ? wish.remainingFen : wish.reservedFen, summary: "截至 \(today) 的心愿预留。",
            rows: [price, progress], destination: .wish(id))
        guard let impact = try? WishImpact(wish: wish, in: snapshot) else {
            if measure.simulatesPurchase {
                throw QuestionClarification("暂时无法试算，请先核对现金余额和资金计划。")
            }
            answer.note = "暂时无法试算，请先核对现金余额和资金计划。"
            return answer
        }
        if measure.simulatesPurchase {
            let daily = measure == .dailyAfterPurchase
            answer.title = "\(wish.draft.name) · \(daily ? "买后日均可用" : "买后可支配")"
            answer.amountFen = daily ? impact.after.dailyFen : impact.after.discretionaryFen
            answer.summary = horizon(impact.after.window) + "。"
            answer.rows = [
                price, Row("抵扣心愿预留", Yuan.format(impact.appliedFen)),
                daily
                    ? Row("买前日均可用", Yuan.format(impact.before.dailyFen))
                    : Row("买前可支配", Yuan.format(impact.before.discretionaryFen)),
                daily
                    ? Row("买后可支配", Yuan.format(impact.after.discretionaryFen))
                    : Row("买后日均可用", Yuan.format(impact.after.dailyFen)),
            ]
            if let day = impact.after.firstCashGapDay {
                answer.insight = "买入后，预计从 \(day) 起现金不足，本期现金缺口为 \(Yuan.format(impact.after.cashGapFen))。"
            } else if let day = impact.after.firstBudgetGapDay {
                answer.insight = "买入后，预计从 \(day) 起预算不足，本期预算缺口为 \(Yuan.format(impact.after.budgetGapFen))。"
            } else {
                answer.insight = "按已录入的本期计划，买后未发现新的资金缺口。"
            }
        } else {
            answer.rows.append(Row("买后可支配", Yuan.format(impact.after.discretionaryFen)))
        }
        if impact.additionalCashGapFen > 0 {
            answer.rows.append(Row("新增现金缺口", Yuan.format(impact.additionalCashGapFen)))
        }
        if impact.additionalGapFen > 0 {
            answer.rows.append(Row("新增预算缺口", Yuan.format(impact.additionalGapFen)))
        }
        let warning = impact.additionalCashGapFen > 0 && impact.additionalGapFen > 0 ? "现金和预算缺口有重叠，不相加。" : ""
        answer.note = "按今天用现金以目标价购买试算，已抵扣心愿预留。" + warning
        answer.destination = .wishImpact(id)
        return answer
    }

    private static func pending(_ snapshot: LedgerSnapshot) -> QuestionAnswer {
        let pending = snapshot.imports.pending.filter(\.isPending)
        let reasons = Dictionary(grouping: pending) { $0.reason?.title ?? "其他待核对" }
        let ordered = reasons.sorted { lhs, rhs in
            lhs.value.count == rhs.value.count ? lhs.key < rhs.key : lhs.value.count > rhs.value.count
        }
        let rows = ordered.prefix(5).map { Row($0.key, "\($0.value.count) 笔") }
        let limit = reasons.count > 5 ? "只列出笔数最多的 5 种原因。" : ""
        return QuestionAnswer(
            title: "待确认账单", summary: "截至 \(snapshot.plan.window.today)，导入记录里有 \(pending.count) 笔待核对。",
            rows: rows, note: "同一笔消费可能有多个来源，待确认金额不合计。" + limit, destination: .imports)
    }
}
