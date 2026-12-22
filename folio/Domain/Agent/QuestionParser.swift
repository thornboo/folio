import Foundation

/// Resolve the user's words against this snapshot. Only the optional topic can
/// originate from a provider. It cannot change a resolved topic or a selector.
enum QuestionParser {
    static func parse(
        _ input: String, in snapshot: LedgerSnapshot, following last: LedgerQuestion? = nil,
        suggested: QuestionIntent? = nil
    ) throws -> LedgerQuestion {
        var terms = try QuestionTerms(input)
        if suggested != nil && BudgetQuestion.localOnly(terms.text) {
            throw QuestionClarification("预算、续费和分时段的小额消费请直接在本机查询。")
        }
        if OutlookQuestion.hasHorizon(terms.text) && !terms.has("订阅", "续费") {
            guard suggested == nil, let outlook = OutlookQuestion(input, words: terms.text) else {
                throw QuestionClarification("可单独查询未来 30、60 或 90 天的现金流、资金缺口、还款压力或规划建议。")
            }
            return LedgerQuestion(intent: .available, measure: .outlook(outlook))
        }
        if terms.has("预算", "订阅", "续费") {
            guard !input.contains(where: \.isNewline), !input.contains(/[0-9０-９]\s+[0-9０-９]/),
                let question = BudgetQuestion(terms.text)
            else { throw QuestionClarification("可以问「我的预算还剩多少」或「近期哪些订阅要续费」。这里只能查询，不能更改设置。") }
            return LedgerQuestion(intent: .available, measure: .budget(question))
        }
        let today = snapshot.plan.window.today
        var filter = QuestionFilter(keyword: try terms.quotedKeyword())
        try terms.normalizeOperators()
        let followUp = terms.has("那", "呢", "再看", "只看", "只算", "仅看", "改看", "换成", "同样", "其中", "这些", "里面")
        let clearAll = terms.take(["不筛选", "清除筛选", "取消筛选"])
        let clearCategory = terms.take(["所有分类", "全部分类", "不限分类", "不分分类"])
        let clearChannel = terms.take(["全部渠道", "所有渠道", "不分渠道", "不限渠道"])
        let clearAccount = terms.take(["所有账户", "全部账户", "不限账户"])
        let unfiltered = clearAll || clearCategory || clearChannel || clearAccount
        try terms.accounts(in: snapshot, filter: &filter)
        let namedWish = try terms.entity(snapshot.wishes.map { ($0.draft.name, $0.id) })
        let namedSaving = try terms.entity(snapshot.savings.goals.map { ($0.draft.name, $0.id) })
        let debtAccount =
            filter.financingKind != nil || filter.accountKind?.isCredit == true
            || snapshot.creditAccounts.contains { $0.id == filter.accountID }
        let dates = try periods(&terms, today: today)
        try terms.amount(in: &filter)
        let perDay = terms.take(["平均每天", "平均一天", "每天平均", "每一天", "日均", "每天", "一天"])
        let perEntry = terms.take(["平均每笔", "每笔平均", "笔均", "单笔平均", "平均一笔"])
        let single = terms.has("单笔", "一笔", "哪笔")
        let gap = terms.has("缺口", "差多少钱", "够不够用", "够不够花", "够用", "够花", "撑到")
        let remaining = terms.has("还差", "差多少")
        let needsPayment = terms.has("要还", "需还", "该还", "应还", "还款日", "什么时候还", "哪天还")
        let wage = terms.has("工资收入", "发了多少工资", "工资多少", "工资有多少", "工资一共")
        let paydayDistance = terms.has("还有几天", "还有多少天", "还剩几天", "还剩多少天")
        let payday = terms.take([
            "下次发工资之前", "下次发工资前", "发工资之前", "发工资前", "下次发薪前", "下个发薪日", "下次发薪日", "下次发薪", "发薪之前", "发薪前", "发薪日", "发薪",
            "工资到账前",
        ])
        let asksDays =
            (paydayDistance || terms.has("什么时候", "几号", "哪天"))
            && (payday || terms.take(["下次发工资", "发工资", "工资什么时候发"]))
        if asksDays { terms.take(["还有几天", "还有多少天", "还剩几天", "还剩多少天", "距离", "离", "哪天", "几号"]) }
        // A reference to the next payday is not a request for only the next bill.
        let wording = terms
        let asksPurchase =
            terms.has("买")
            && terms.has(
                "还剩", "能花", "买得起", "能买", "能买吗", "能不能买", "如果", "现在买", "买完", "买后", "买了以后", "影响", "假如", "可支配")
        let continueGoal = namedWish == nil && namedSaving == nil && last != nil && (followUp || asksPurchase)
        let wish = namedWish ?? (continueGoal && (remaining || asksPurchase) ? last?.wishID : nil)
        let saving = namedSaving ?? (continueGoal && remaining && !asksPurchase ? last?.savingsID : nil)
        let buying = wish != nil && asksPurchase
        if buying {
            terms.take([
                "如果", "假如", "会不会影响", "影响", "下次还款", "现在就买", "购买", "买了以后", "买得起", "能不能买", "能买", "买了", "买完", "买后", "买",
                "以后", "后", "还能花", "能花", "可支配金额", "可支配", "还剩",
            ])
        }
        let available = terms.take([
            "可支配金额", "可支配", "每天可以花", "还能花", "可以花", "能花", "可花", "能用", "可用", "够不够用", "够不够花", "够花", "够用", "能撑", "资金缺口",
            "缺口",
        ])
        let asksCash =
            terms.has("有多少钱", "还有多少钱", "还有多少", "还剩多少")
            && !terms.has("收入", "支出", "消费", "结余", "还款", "退款", "花", "待", "欠", "没还", "未还", "储蓄", "心愿")
        let balance =
            terms.take(["现金余额", "现金总额", "手头现金", "手上现金", "账户余额", "余额", "手头", "手上", "账上", "卡里", "账户里"])
            || (asksCash && wish == nil && saving == nil)
        let due = terms.take([
            "待付账单", "待付款", "待付", "要到期", "到期", "要交", "应付", "要付", "要还", "该还", "应还", "需还", "还款日", "什么时候还款", "什么时候还",
            "哪天还款",
            "哪天还", "逾期", "待缴", "应缴",
            "还要付",
        ])
        let debt = terms.take(["信用欠款", "负债", "欠款", "欠了", "欠", "未还", "没还", "债务", "已出账", "未出账"])
        let savings = terms.take(["储蓄目标", "储蓄", "存钱", "存了", "存下", "已存", "攒了", "攒下", "攒钱", "预留"])
        let wishes = terms.take(["心愿单", "愿望单", "心愿", "愿望", "想买", "买得起", "能不能买", "能买吗", "买了以后", "买完", "还差"])
        let pending = terms.take(["待确认", "待处理", "待核对", "待审核", "需要确认", "未确认", "没确认", "疑似重复", "异常账单"])
        let small = terms.take(["小额消费", "小额", "小钱", "小笔", "零碎", "零散", "小开销"])
        let merchants = terms.take(["商户", "商家", "店家", "哪家店", "哪一家", "哪家", "哪间", "哪些店", "花给谁"])
        let top = terms.take(["最大的一笔", "最大一笔", "最贵的一笔", "最高的一笔", "最大", "最贵", "最狠"])
        let largest = top || (single && terms.has("最多", "最高"))
        let refunds = terms.take(["收到的退款", "收到了多少退款", "收到多少退款", "退款到账", "退款", "退回了", "退回", "已退了", "退了", "退钱", "返款"])
        let transfers = terms.take(["转账", "互转", "转了", "划转"])
        let repayments = terms.take(["还款", "还了", "还过", "偿还", "还钱"])
        let summary = terms.take(["收支结余", "收支", "结余", "净收入", "盈余", "入不敷出"])
        let income = terms.take(["收入", "赚了", "赚到", "挣了", "进账", "入账", "收到", "挣到"])
        let expenses = terms.take([
            "多花了", "少花了", "钱都去哪儿了", "钱都去哪了", "钱去哪了", "钱都跑哪儿去了", "钱都跑哪了", "花在哪儿", "花哪里", "支出", "开销", "开支", "花费", "花销",
            "消费",
            "花了", "花掉", "花得", "花的", "花去", "花在", "花到", "用掉", "花出去", "花", "付款",
        ])
        filter.category = try terms.category(in: snapshot)
        let isSalary = wage || ["工资", "奖金", "兼职"].contains(filter.category ?? "")
        let requested: QuestionIntent? = {
            if pending { return .pending }
            if wish != nil && (wishes || savings || !expenses) { return .wishes }
            if saving != nil || savings { return .savings }
            if wishes { return .wishes }
            if debt || needsPayment || (debtAccount && (due || balance)) { return .debt }
            if due { return .due }
            if available || payday || asksDays { return .available }
            if balance { return .balance }
            if refunds { return .refunds }
            if transfers { return .transfers }
            if repayments { return .repayments }
            if summary || ((income || isSalary) && expenses) { return .summary }
            if income || isSalary { return .income }
            if small { return .small }
            if merchants && filter.keyword == nil { return .merchants }
            if largest { return .largest }
            if expenses { return .expenses }
            return nil
        }()

        let matched = [
            pending, wish != nil || (wishes && saving == nil && !savings), saving != nil || (savings && wish == nil),
            due || debt, available || asksDays || (payday && !due && !debt && !buying),
            balance && !available && !payday && !debt && !due,
        ]
        let flows = [
            refunds, transfers, repayments && !due && !debt,
            income || summary || expenses || small || largest || merchants,
        ]
        guard matched.count(where: { $0 }) + flows.count(where: { $0 }) <= 1,
            !(largest && (income || small || merchants)), !(income && (small || merchants))
        else { throw QuestionClarification("这里有几个不同的问题，请先选一个，比如「本月收支」或「本月还款」。") }

        if largest { terms.take(["哪一笔", "哪笔", "一笔", "最多", "最高"]) }
        if merchants || filter.byChannel != nil || wording.has("分类", "哪类", "哪一类", "哪个类别", "花在", "花哪") {
            terms.take(["最多", "最高", "哪个", "更多", "主要", "哪"])
        }
        if income && expenses { terms.take(["够覆盖", "能覆盖"]) }
        if available || payday { terms.take(["本期"]) }
        if filter.category != nil { terms.take(["方面"]) }
        if due || debt { terms.take(["下一笔", "下笔", "下次", "下一次", "下一张", "本期", "下回", "哪天"]) }
        if wish != nil || saving != nil || savings { terms.take(["距离目标", "离目标", "距目标", "已经"]) }
        if filter.minFen != nil || filter.maxFen != nil { terms.take(["每笔"]) }
        let keyword = try remainingKeyword(&terms, in: snapshot)
        if let keyword {
            guard filter.keyword == nil else { throw QuestionClarification("一次只查一个商户或备注关键词。") }
            filter.keyword = keyword
        }
        let inherit = last != nil && (followUp || requested == nil || dates.compare || largest)
        let prior = inherit ? last : nil
        let hasCondition = filter != QuestionFilter()
        guard
            requested != nil || dates.current != nil || dates.compare || hasCondition || unfiltered || perDay
                || perEntry || suggested != nil
        else {
            throw unknown
        }
        if let suggested, suggested == .unclear || (requested != nil && suggested != requested) {
            throw QuestionClarification("模型和本机未能确认同一个问题。请直接用本机查询，或换个更具体的说法。")
        }
        let fallback: QuestionIntent? = debtAccount ? .debt : (hasCondition ? .expenses : nil)
        guard let intent = requested ?? suggested ?? prior?.intent ?? fallback, intent != .unclear else {
            throw unknown
        }
        if intent.usesPeriod, let prior, prior.intent.usesPeriod, !clearAll {
            filter.inherit(
                from: prior.filter,
                includingCategory: prior.intent == intent || (prior.intent != .income && intent != .income))
            if clearChannel {
                filter.channel = nil
                filter.byChannel = nil
            }
            if clearCategory { filter.category = nil }
            if clearAccount {
                filter.accountID = nil
                filter.accountKind = nil
            }
        }
        if let prior, intent == prior.intent, intent == .debt || intent == .balance,
            filter.accountID == nil, filter.accountKind == nil, !clearAll, !clearAccount
        {
            filter.accountID = prior.filter.accountID
            filter.accountKind = prior.filter.accountKind
        }
        var query = LedgerQuestion(intent: intent, filter: filter, wishID: wish, savingsID: saving)
        if intent == .debt {
            query.creditDebtOnly =
                wording.has("信用欠款")
                || (prior?.creditDebtOnly == true && !clearAll && !clearAccount && filter.financingKind == nil)
        }
        if perDay && perEntry { throw unknown }
        if perDay {
            query.measure = .daily
        } else if perEntry {
            query.measure = .perEntry
        } else if requested == nil, let prior, prior.intent == intent, intent.usesPeriod {
            query.measure = prior.measure
        }
        if intent.usesPeriod {
            guard wish == nil, saving == nil else { throw unknown }
            let main = dates.current ?? (dates.recent ? nil : prior?.period)
            let label = dates.defaultLabel ?? (small || dates.recent ? "近30天" : "本月")
            let period = try main ?? QuestionPeriod.parse(label, today: today)
            guard let period else { throw unknown }
            query.period = period
            if dates.compare {
                if let label = dates.defaultLabel, dates.baseline == nil {
                    let expected = try QuestionPeriod.parse(label, today: today)
                    guard period.start == expected?.start && period.end == expected?.end else {
                        throw QuestionClarification("请用相同单位比较同期，例如「本月比上月同期多花了多少」。")
                    }
                }
                let baseline = try dates.baseline ?? period.previous(today: today)
                guard period.start != baseline.start || period.end != baseline.end else {
                    throw QuestionClarification("两个时间段相同，请换一个对比期。")
                }
                query.comparison = baseline
            }
        } else {
            let isMonth = ["本月", "这个月", "这月"].contains(dates.current?.label ?? "")
            let isToday = dates.current?.isSingleDay(today) == true
            let inherited = requested == nil && intent == prior?.intent ? prior?.measure : nil
            let asksPayment =
                due || needsPayment || [.dueThisMonth, .dueThisWindow, .todayDue, .nextDue].contains(inherited)
            let monthly = isMonth && (intent == .savings || intent == .due || (intent == .debt && asksPayment))
            guard !dates.compare, !dates.recent, dates.current == nil || isToday || monthly else {
                throw QuestionClarification("这项数据只反映当前账本。查历史时，可以问「上月支出」或「上月已还款」。")
            }
            if intent == .available && gap && !perDay { query.measure = .gap }
            if intent == .available && asksDays && !perDay { query.measure = .daysToPayday }
            if intent == .savings && monthly { query.measure = .monthlySaved }
            if remaining && (intent == .wishes || intent == .savings) { query.measure = .remaining }
            if buying {
                guard !perEntry, !remaining else { throw unknown }
                query.measure = perDay ? .dailyAfterPurchase : .afterPurchase
            } else if let prior, prior.measure.simulatesPurchase, let wish = prior.wishID,
                followUp, !unfiltered, intent == .available || (requested == nil && perDay)
            {
                guard !asksDays, !gap, !perEntry, filter == QuestionFilter() else { throw unknown }
                query = LedgerQuestion(
                    intent: .wishes, wishID: wish, measure: perDay ? .dailyAfterPurchase : .afterPurchase)
            }
            if intent == .due || intent == .debt {
                let scopes: [(Bool, QuestionMeasure)] = [
                    (monthly, .dueThisMonth),
                    (isToday && asksPayment, .todayDue),
                    (wording.has("下次", "下笔", "下一次", "下一笔", "还款日", "什么时候还", "哪天还", "下一张", "什么时候到期", "哪天到期"), .nextDue),
                    (wording.has("逾期"), .overdue),
                    (wording.has("已出账"), .billed),
                    (wording.has("未出账"), .unbilled),
                ]
                let measures = scopes.filter { $0.0 }.map { $0.1 }
                guard measures.count <= 1, !perDay, !perEntry else { throw unknown }
                query.measure =
                    measures.first ?? inherited ?? (intent == .debt && asksPayment ? .dueThisWindow : .total)
            }
        }
        return query
    }

    private static let unknown = QuestionClarification("我还没看懂想查哪笔钱。可以问「这个月花了多少钱」或「发薪前还能花多少」。")

    private struct Dates {
        var current: QuestionPeriod?
        var baseline: QuestionPeriod?
        var defaultLabel: String?
        var compare = false
        var recent = false
    }

    private static func periods(_ terms: inout QuestionTerms, today: String) throws -> Dates {
        var dates = Dates()
        let pattern = #"(?:相比|对比|比起|比|和|跟|与)(上个?月|上个?星期|上周|昨天|去年|[0-9]{1,2}月)(同期)?(?:相比|对比|比一比|比)?"#
        let matcher = try NSRegularExpression(pattern: pattern)
        let text = terms.text
        if let match = matcher.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let span = Range(match.range, in: text), let word = Range(match.range(at: 1), in: text)
        {
            guard text[span].contains("比") else { throw unknown }
            dates.compare = true
            terms.text.removeSubrange(span)
            let other = String(text[word])
            if match.range(at: 2).location == NSNotFound {
                dates.baseline = try QuestionPeriod.parse(other, today: today)
            } else if !other.hasPrefix("上") {
                throw QuestionClarification("请用「上月同期」或明确的对比时间段。")
            }
            switch other {
            case "昨天": dates.defaultLabel = "今天"
            case "去年": dates.defaultLabel = "今年"
            case "上周", "上星期", "上个星期": dates.defaultLabel = "本周"
            default: dates.defaultLabel = "本月"
            }
        }
        if terms.take(["环比", "与上期相比", "和上期比", "比上期", "对比上期", "和上一期比", "比上一期", "对比上一期"]) {
            dates.compare = true
        }
        dates.current = try QuestionPeriod.parse(terms.text, today: today)
        if dates.current != nil {
            terms.text = try QuestionPeriod.removingDates(from: terms.text)
            terms.take(["至今", "到现在", "以来", "至", "~", "—", "-"])
        }
        dates.recent = terms.take(["最近", "近期", "近来"])
        return dates
    }

    private static func remainingKeyword(_ terms: inout QuestionTerms, in snapshot: LedgerSnapshot) throws -> String? {
        // Remove conversational scaffolding after dates, money and ledger names.
        // Keep any unexplained text as a constraint, even if a topic is known.
        terms.take([
            "帮我看一下", "帮我看看", "能不能告诉我", "告诉我", "我想知道", "我想查询", "我想查", "帮我查询", "帮我查", "帮我算", "查询", "顺便",
            "请问", "麻烦", "查一下", "看一下", "算一下", "看看", "查查", "查一查", "看一看", "统计一下", "统计",
            "一共", "总共", "总计", "合计", "加起来", "分别", "多少次", "多少钱", "多少笔", "多少", "几笔", "几次", "到底", "是啥",
            "有哪些", "哪些", "怎么样", "如何", "是什么", "什么时候", "怎么回事", "在哪里", "哪里", "哪儿",
            "买了什么", "买什么", "在哪", "哪了", "怎么", "用途", "构成", "分布", "去向", "大头", "排行", "排名",
            "哪一类", "哪个分类", "哪个类别", "哪类", "什么", "多了", "少了", "变多", "变少", "多吗", "涨了",
            "降了", "差额", "单笔",
            "当下", "当前", "现在", "目前", "接下来",
            "资金", "情况", "记录", "明细", "账单", "账本", "流水", "交易", "账户", "分类", "类别", "来源", "渠道",
            "通过", "用了", "使用", "支付", "来自", "相关", "备注包含", "备注", "包含", "有关", "进度", "目标",
            "再看", "只看", "只算", "仅看", "改看", "换成", "同样", "其中", "这些", "里面", "以上", "总额", "金额",
            "还有", "还剩", "剩下", "剩余", "差了", "只有", "所有", "全部", "有没有", "是不是", "是否",
        ])
        let punctuation = CharacterSet(charactersIn: "。，、？！?.,!～~？：:；;")
        let filler = CharacterSet(charactersIn: "那我请想看查算下从到在用走去买付钱有是了的吗呢啊呀吧共里上都和还多整给喝跟与")
        let word = terms.text.trimmingCharacters(in: punctuation.union(filler))
        guard !word.isEmpty else { return nil }
        guard word.count >= 2,
            snapshot.entries.contains(where: { entry in
                !entry.isReversed
                    && [entry.memo, QuestionLedger.merchant(for: entry, in: snapshot)].contains {
                        $0.map { QuestionTerms.normalized($0).contains(word) } == true
                    }
            })
        else {
            throw QuestionClarification("有些条件没能识别。请用账本里的名称，或给商户、备注加引号，例如「咖啡」花了多少。")
        }
        return word
    }
}

extension QuestionFilter {
    fileprivate mutating func inherit(from previous: Self, includingCategory: Bool) {
        if accountID == nil && accountKind == nil {
            accountID = previous.accountID
            accountKind = previous.accountKind
        }
        if channel == nil && byChannel == nil {
            channel = previous.channel
            byChannel = previous.byChannel
        }
        if includingCategory {
            category = category ?? previous.category
            keyword = keyword ?? previous.keyword
        }
        if minFen == nil && maxFen == nil {
            minFen = previous.minFen
            maxFen = previous.maxFen
        }
    }
}
