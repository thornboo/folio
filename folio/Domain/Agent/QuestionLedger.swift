import Foundation

/// Each posted transaction contributes at most once, even when multiple statements corroborate it.
enum QuestionLedger {
    static func answer(_ query: LedgerQuestion, in snapshot: LedgerSnapshot, limitFen: Int64) throws -> QuestionAnswer {
        guard query.intent.usesPeriod, let period = query.period, query.wishID == nil, query.savingsID == nil else {
            throw QuestionClarification("请指定要查询的收支类型和时间范围。")
        }
        let scope = try Scope(query, in: snapshot, limitFen: limitFen)
        do {
            let current = try scope.report(period, in: snapshot)
            var answer = QuestionAnswer(
                title: scope.measureName + query.intent.title, amountFen: current.amount,
                summary: ([current.dates, current.count] + scope.labels).joined(separator: " · "),
                note: scope.measureNote + scope.note, insight: current.insight)
            if let evidence = current.evidence(for: query) { answer.evidence.append(evidence) }
            if let comparison = query.comparison {
                guard comparison.start != period.start || comparison.end != period.end else {
                    throw QuestionClarification("请选择两个不同的时间段进行比较。")
                }
                let prior = try scope.report(comparison, in: snapshot)
                let value = prior.amount.map(Yuan.format) ?? "暂无记录"
                answer.rows.append(.init("对比期\(scope.measureName) \(prior.dates) · \(prior.count)", value))
                if let amount = current.amount, let baseline = prior.amount {
                    let (change, overflow) = amount.subtractingReportingOverflow(baseline)
                    guard !overflow else { throw SpendingPlan.Failure.amountOverflow }
                    let difference = (change > 0 ? "+" : "") + Yuan.format(change)
                    let magnitude = Yuan.format(change).drop(while: { $0 == "−" })
                    let trend = change > 0 ? "多" : "少"
                    let verb = query.intent == .expenses || query.intent == .small ? "花" : ""
                    answer.insight = change == 0 ? "和对比期持平。" : "本期\(scope.measureName)\(trend)\(verb)了 \(magnitude)。"
                    answer.rows.append(.init("\(scope.measureName)较对比期", change == 0 ? "持平" : difference))
                }
                if let evidence = prior.evidence(for: query) { answer.evidence.append(evidence) }
            }
            let slots = 5 - answer.rows.count
            answer.rows += current.rows.prefix(slots)
            if current.rows.count > slots {
                answer.note = (answer.note ?? "") + "明细仅列前 \(slots) 项，合计包含所有符合条件的流水。"
            }
            return answer
        } catch is SpendingPlan.Failure {
            throw QuestionClarification("金额超出可计算范围，请缩短查询时段或增加筛选条件。")
        }
    }

    /// A matched statement can describe a manual entry without owning it.
    /// When sources disagree, prefer the payment platform over the funding bank.
    static func merchant(for entry: LedgerEntry, in snapshot: LedgerSnapshot) -> String? {
        guard entry.financing == nil else { return nil }
        if let confirmed = entry.canonicalMerchant { return confirmed }
        var platform = Set<String>()
        var bank = Set<String>()
        for event in sources(for: entry, in: snapshot) {
            let name = event.line.merchant
            guard event.line.identifiedMerchant, RuleSource.identified(name, provider: event.source),
                !StatementSource.allCases.contains(where: { $0.name == channel(name) })
            else { continue }
            if event.source == .bank {
                bank.insert(name)
            } else {
                platform.insert(name)
            }
        }
        let names = platform.isEmpty ? bank : platform
        return names.count == 1 ? names.first : nil
    }

    private static func sources(for entry: LedgerEntry, in snapshot: LedgerSnapshot) -> [ImportEvidence] {
        guard !entry.isReversed else { return [] }
        return (snapshot.imports.linked[entry.id] ?? []).filter {
            $0.transactionID == entry.id && !$0.undone && $0.state == "accepted"
                && (!$0.createdEntry || $0.hasActiveEntry)
        }
    }

    private static func channel(_ name: String?) -> String? {
        switch cleaned(name) {
        case "微信", "微信支付": StatementSource.wechat.name
        case "支付宝支付": StatementSource.alipay.name
        case "银联云闪付": StatementSource.unionPay.name
        case let value: value
        }
    }

    static func paymentChannel(_ entry: LedgerEntry, in snapshot: LedgerSnapshot) -> String? {
        let recorded = channel(entry.channel)
        guard recorded == nil || recorded == StatementSource.bank.name else { return recorded }
        let platforms = Set(sources(for: entry, in: snapshot).map(\.source).filter { $0 != .bank })
        return platforms.count == 1 ? platforms.first?.name : recorded
    }

    /// The user can ask about the amount repaid or the cost of the same payment.
    /// The evidence list must use the same measure as the answer.
    static func amount(for entry: LedgerEntry, intent: QuestionIntent, category: String? = nil) -> Int64 {
        if entry.kind == .expense, let category {
            // Disjoint portions are bounded by the original ticket price.
            return entry.expensePortions.reduce(0) { $0 + ($1.matches(category: category) ? $1.amountFen : 0) }
        }
        return switch intent {
        case .repayments, .transfers, .refunds: entry.amountFen
        case .income: entry.incomeFen
        case .summary: entry.incomeFen > 0 ? entry.incomeFen : entry.expenseFen
        default: entry.expenseFen
        }
    }

    private struct Report {
        let dates: String
        let amount: Int64?
        let count: String
        let rows: [QuestionAnswer.Row]
        let ids: [String]
        var insight: String?

        func evidence(for query: LedgerQuestion) -> QuestionAnswer.Evidence? {
            guard !ids.isEmpty else { return nil }
            return .init(
                title: "\(dates) · \(ids.count) 笔", entryIDs: ids, intent: query.intent, category: query.filter.category
            )
        }
    }

    private struct Scope {
        let intent: QuestionIntent
        let measure: QuestionMeasure
        let filter: QuestionFilter
        let limitFen: Int64
        let accountIDs: Set<String>?
        let labels: [String]
        let originals: [String: LedgerEntry]

        init(_ query: LedgerQuestion, in snapshot: LedgerSnapshot, limitFen: Int64) throws {
            let additive: [QuestionIntent] = [.expenses, .small, .income, .transfers, .repayments, .refunds]
            let average = query.measure == .daily || query.measure == .perEntry
            guard query.measure == .total || (average && additive.contains(query.intent)) else {
                throw QuestionClarification("这项查询不支持所选统计方式，请改查期间合计。")
            }
            measure = query.measure
            var filter = query.filter
            guard filter.accountID == nil || filter.accountKind == nil else {
                throw QuestionClarification("一次只查一个账户或一种账户类型。")
            }
            guard (filter.minFen ?? 0) >= 0, (filter.minFen ?? 0) <= (filter.maxFen ?? .max),
                query.intent != .small || limitFen > 0
            else { throw QuestionClarification("请检查单笔金额的上下限。") }
            var labels: [String] = []
            if let kind = filter.financingKind {
                let ids = snapshot.financingPlans.filter { $0.kind == kind }.map(\.accountID)
                guard !ids.isEmpty else { throw QuestionClarification("账本中没有对应类型的借贷记录。") }
                accountIDs = Set(ids)
                labels.append(kind.title)
            } else if filter.accountID != nil || filter.accountKind != nil {
                let accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts).filter {
                    (filter.accountID == nil || filter.accountID == $0.id)
                        && (filter.accountKind == nil || filter.accountKind == $0.kind)
                }
                guard let first = accounts.first else { throw QuestionClarification("请指定账本中已有的账户。") }
                accountIDs = Set(accounts.map(\.id))
                if let kind = filter.accountKind {
                    switch kind {
                    case .cash: labels.append("现金账户")
                    case .bank: labels.append("银行卡")
                    case .wallet: labels.append("数字钱包")
                    case .cashFund: labels.append("余额类资金")
                    case .creditCard: labels.append("信用卡")
                    case .payLater: labels.append("先用后付")
                    default: throw QuestionClarification("请选择可用的资金或信用账户。")
                    }
                } else {
                    labels.append(first.name)
                }
            } else {
                accountIDs = nil
            }
            if let category = filter.category {
                guard cleaned(category) != nil, query.intent != .transfers, query.intent != .repayments else {
                    throw QuestionClarification("请为收支或退款指定有效的分类。")
                }
                labels.append("分类「\(category)」")
            }
            if let value = filter.channel {
                guard let name = channel(value),
                    StatementSource.allCases.contains(where: { $0.name == name }) || ["现金", "其他"].contains(name)
                else { throw QuestionClarification("请指定账本支持的支付渠道。") }
                filter.channel = name
                labels.append("渠道「\(name)」")
            }
            if let channels = filter.byChannel {
                guard filter.channel == nil, [.expenses, .small, .income, .refunds].contains(query.intent),
                    channels.count <= 5, Set(channels).count == channels.count,
                    channels.allSatisfy({ ["支付宝", "微信支付", "云闪付", "银行", "现金"].contains($0) })
                else { throw QuestionClarification("请按渠道查消费、收入或退款。") }
                labels.append(channels.isEmpty ? "按支付渠道" : channels.joined(separator: "、"))
            }
            if let keyword = filter.keyword {
                guard cleaned(keyword) != nil else { throw QuestionClarification("请输入商户名或备注关键词。") }
                filter.keyword = QuestionTerms.normalized(keyword)
                labels.append("商户或备注含「\(keyword)」")
            }
            if let min = filter.minFen { labels.append("单笔 ≥ \(Yuan.format(min))") }
            if let max = filter.maxFen { labels.append("单笔 ≤ \(Yuan.format(max))") }
            if query.intent == .small { labels.append("原价 ≤ \(Yuan.format(limitFen))") }
            var originals: [String: LedgerEntry] = [:]
            if query.intent == .refunds && filter.category != nil {
                for entry in snapshot.entries where entry.kind == .expense && !entry.isReversed {
                    originals[entry.id] = entry
                }
            }
            self.originals = originals
            self.labels = labels
            self.intent = query.intent
            self.filter = filter
            self.limitFen = limitFen
        }

        var measureName: String {
            measure == .daily ? "日均" : (measure == .perEntry ? "笔均" : "")
        }

        var measureNote: String {
            switch measure {
            case .daily: "按区间内全部自然日计算，含无流水的日期，四舍五入到分。"
            case .perEntry: "按符合条件的有效笔数计算，四舍五入到分。没有有效流水时不计算笔均。"
            default: ""
            }
        }

        var note: String {
            switch intent {
            case .refunds: "按退款到账日统计，分类沿用原消费。退款已冲减原消费，不计入收入。"
            case .transfers: "按转账日统计，含转入和转出。每笔只计一次，不计入收支。"
            case .repayments: "按实际还款日统计全部还款金额。其中只有实付利息和手续费计入支出。"
            case .income: "含收回借款时实收的利息和手续费。借入、收回本金、退款、转账、代付和报销回款不计入收入。"
            case .merchants: "仅按已识别的商户汇总个人承担的消费净额，已扣除关联退款。"
            case .summary: "结余为收入减去个人净支出。退款冲减原消费，代付和报销回款不计收入，借贷只计实收实付的利息和手续费。"
            case .expenses: "消费只计个人承担的部分，已扣除关联退款。还款只计实付的利息和手续费，借出本金不计入支出。"
            default: "按消费日统计个人净支出，已扣除关联退款，不含已全额退款的消费。"
            }
        }

        private func includes(_ kind: EntryKind) -> Bool {
            switch intent {
            case .largest, .merchants, .small: kind == .expense
            case .expenses: kind == .expense || kind == .repayment
            case .income: kind == .income || kind == .collection
            case .summary: kind == .income || kind == .expense || kind == .repayment || kind == .collection
            case .refunds: kind == .refund
            case .transfers: kind == .transfer
            case .repayments: kind == .repayment
            default: false
            }
        }

        private func matches(_ entry: LedgerEntry, in snapshot: LedgerSnapshot) -> Bool {
            if let accountIDs, !accountIDs.contains(entry.draft.accountID),
                entry.draft.destinationID.map(accountIDs.contains) != true
            {
                return false
            }
            if let category = filter.category, entry.kind != .expense {
                let source = entry.originalExpenseID.flatMap { originals[$0] } ?? entry
                if category == "未分类" {
                    guard source.reportingCategory == nil else { return false }
                } else if category != source.reportingCategory && category != source.primaryCategory {
                    return false
                }
            }
            if let expected = filter.channel, paymentChannel(entry, in: snapshot) != expected { return false }
            if let term = filter.keyword {
                if let memo = entry.memo, QuestionTerms.normalized(memo).contains(term) { return true }
                guard let name = merchant(for: entry, in: snapshot) else { return false }
                return QuestionTerms.normalized(name).contains(term)
            }
            return true
        }

        func report(_ period: QuestionPeriod, in snapshot: LedgerSnapshot) throws -> Report {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            guard let start = CreditCycle.date(period.start, timeZone: .gmt),
                let end = CreditCycle.date(period.end, timeZone: .gmt), start <= end,
                period.end <= snapshot.plan.window.today,
                let span = calendar.dateComponents([.day], from: start, to: end).day, span < 366
            else { throw QuestionClarification("请指定截至今天、最长 366 天的有效时间范围。") }
            let dates = period.start == period.end ? period.start : "\(period.start) 至 \(period.end)"
            let days = period.start...period.end
            var ids: [String] = []
            var total: Int64 = 0
            var income: Int64 = 0
            var unknown = 0
            var groups: [String: (amount: Int64, count: Int)] = [:]
            var largest: [QuestionAnswer.Row] = []
            for channel in filter.byChannel ?? [] { groups[channel] = (0, 0) }
            for entry in snapshot.entries {
                guard !entry.isReversed, days.contains(entry.businessDay), includes(entry.kind),
                    matches(entry, in: snapshot)
                else { continue }
                guard entry.amountFen > 0, (0...entry.amountFen).contains(entry.refundedFen) else {
                    throw QuestionClarification("有流水的金额或退款异常，请先核对账单。")
                }
                if intent == .small && !SmallSpending.includes(entry, limitFen: limitFen) { continue }
                let net = QuestionLedger.amount(for: entry, intent: intent, category: filter.category)
                guard net > 0, net >= (filter.minFen ?? 0), net <= (filter.maxFen ?? .max) else { continue }
                if intent == .largest {
                    guard net >= total else { continue }
                    if net > total {
                        total = net
                        ids.removeAll(keepingCapacity: true)
                        largest.removeAll(keepingCapacity: true)
                    }
                    ids.append(entry.id)
                    if largest.count < 5 {
                        let name =
                            merchant(for: entry, in: snapshot) ?? entry.memo ?? filter.category
                            ?? (entry.expenseParts.isEmpty ? entry.category : nil) ?? entry.accountName
                        largest.append(.init(name, entry.businessDay))
                    }
                    continue
                }

                let breakdown: [String: Int64]
                switch intent {
                case _ where filter.byChannel != nil:
                    let channel = paymentChannel(entry, in: snapshot) ?? "未注明渠道"
                    if let channels = filter.byChannel, !channels.isEmpty, !channels.contains(channel) { continue }
                    breakdown = [channel: net]
                case .merchants:
                    guard let name = merchant(for: entry, in: snapshot) else {
                        unknown += 1
                        continue
                    }
                    breakdown = [name: net]
                case .transfers, .repayments:
                    let group =
                        entry.financing?.kind.title ?? (entry.accountName + " → " + (entry.destinationName ?? "未注明账户"))
                    breakdown = [group: net]
                case .summary: breakdown = [entry.incomeFen > 0 ? "收入" : "净支出": net]
                case .refunds: breakdown = [entry.accountName: net]
                case .small, .expenses:
                    breakdown = entry.categoryTotals(primary: intent == .small, matching: filter.category)
                default: breakdown = [entry.reportingCategory ?? "未分类": net]
                }
                if intent == .summary && entry.incomeFen > 0 {
                    income = try sumFen(income, net)
                } else {
                    total = try sumFen(total, net)
                }
                for (group, amount) in breakdown {
                    let previous = groups[group, default: (0, 0)]
                    groups[group] = (try sumFen(previous.amount, amount), previous.count + 1)
                }
                ids.append(entry.id)
            }
            var count = ids.isEmpty ? "没有符合条件的流水" : "\(ids.count) 笔"
            if intent == .largest {
                if ids.count > 1 { count = "\(ids.count) 笔并列最大" }
                return Report(dates: dates, amount: ids.isEmpty ? nil : total, count: count, rows: largest, ids: ids)
            }
            if intent == .merchants {
                count = "已识别 \(groups.count) 家商户，\(ids.count) 笔"
                if unknown > 0 { count += "，另有 \(unknown) 笔商户不明" }
                if ids.isEmpty && unknown > 0 {
                    return Report(dates: dates, amount: nil, count: count, rows: [], ids: [])
                }
            }
            let keys =
                intent == .summary
                ? ["收入", "净支出"]
                : groups.keys.sorted { lhs, rhs in
                    let a = groups[lhs]?.amount ?? 0
                    let b = groups[rhs]?.amount ?? 0
                    return a == b ? lhs < rhs : a > b
                }
            var rows = keys.prefix(6).map { name -> QuestionAnswer.Row in
                let item = groups[name, default: (0, 0)]
                let suffix = measure == .total ? "" : "合计"
                return .init("\(name)\(suffix) · \(item.count) 笔", Yuan.format(item.amount))
            }
            var amount: Int64? = intent == .summary ? income - total : total
            var insight: String?
            if !ids.isEmpty, intent == .summary {
                insight = income == total ? "这段时间收支持平。" : (income > total ? "这段时间收入高于支出。" : "这段时间支出超过了收入。")
            } else if let first = keys.first, let group = groups[first], measure == .total,
                [.expenses, .small, .merchants].contains(intent)
            {
                if keys.count == 1 && ids.count > 1 {
                    let average = try average(total, by: Int64(ids.count))
                    insight = "这 \(ids.count) 笔平均每笔 \(Yuan.format(average))。"
                } else if keys.count > 1 && group.amount > (groups[keys[1]]?.amount ?? 0) {
                    insight = "「\(first)」的支出最多，共 \(Yuan.format(group.amount))。"
                }
            }
            if measure != .total {
                if measure == .daily { count = "\(span + 1) 天 · \(count)" }
                let divisor = Int64(measure == .daily ? span + 1 : ids.count)
                rows.insert(.init("本期合计", Yuan.format(total)), at: 0)
                amount = divisor == 0 ? nil : try average(total, by: divisor)
            }
            return Report(dates: dates, amount: amount, count: count, rows: rows, ids: ids, insight: insight)
        }

        private func average(_ total: Int64, by divisor: Int64) throws -> Int64 {
            // Compare the remainder to the distance to the next fen without doubling it.
            let remainder = total % divisor
            return try sumFen(total / divisor, remainder >= divisor - remainder ? 1 : 0)
        }
    }
}
