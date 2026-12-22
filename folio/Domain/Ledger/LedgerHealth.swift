import Foundation

/// A read-only snapshot check. A measured discrepancy is distinct from a
/// possible explanation, and neither is authority to post an adjustment.
struct LedgerHealth: Sendable {
    enum Kind: String, Sendable {
        case cash, spending, debt, negative, overLimit, difference, refund, split
        case missing, duplicate, changedAmount, pending, fund, bill, payment, income, claim
    }

    enum Target: Sendable {
        case balances, plan, imports
        case balance(String)
        case account(String)
        case credit(String)
        case statement(String, String)
        case today(String)
        case entry(String)
        case funds(String)
        case financing(String)
    }

    struct Finding: Identifiable, Sendable {
        let id: String
        let kind: Kind
        let title: String
        let detail: String
        let target: Target

        init(_ kind: Kind, _ key: String, _ title: String, _ detail: String, _ target: Target) {
            self.id = "\(kind.rawValue).\(key)"
            self.kind = kind
            self.title = title
            self.detail = detail
            self.target = target
        }
    }

    private(set) var issues: [Finding] = []
    private(set) var reminders: [Finding] = []
    var count: Int { issues.count + reminders.count }

    init(snapshot: LedgerSnapshot) {
        let today = snapshot.plan.window.today
        var seen = Set<String>()
        let active = snapshot.entries.filter { !$0.isReversed && seen.insert($0.id).inserted }
        balances(snapshot, today: today)
        let paired = differences(snapshot, active: active)
        journal(snapshot, active: active, paired: paired, today: today)
        outstanding(snapshot, today: today)
    }

    private mutating func balances(_ book: LedgerSnapshot, today: String) {
        // Cash is signed: clamping individual accounts before summing hides overdrafts.
        var total: Int64? = book.accounts.isEmpty ? nil : 0
        for account in book.accounts {
            let (net, underflow) = account.balanceFen.subtractingReportingOverflow(account.heldFen)
            if account.balanceFen < account.heldFen {
                let detail = "账面 \(Yuan.format(account.balanceFen))，冻结 \(Yuan.format(account.heldFen))。"
                issues.append(.init(.negative, account.id, "\(account.name) 可用余额为负", detail, .balance(account.id)))
            }
            if let value = total {
                let (next, overflow) = value.addingReportingOverflow(net)
                total = underflow || overflow ? nil : next
            }
        }
        if total != book.cashFen || book.cashFen != book.plan.cashFen || (!book.accounts.isEmpty && total == nil) {
            issues.append(.init(.cash, today, "可用资金无法核对", "请核对各账户余额、冻结金额和资金计划中的可用现金。", .balances))
        }
        for card in book.creditAccounts {
            if card.overLimitFen > 0 {
                issues.append(
                    .init(
                        .overLimit, card.id, "\(card.name) 超出授信额度", "超出 \(Yuan.format(card.overLimitFen))，请核对账单和额度。",
                        .credit(card.id)))
            }
            for bill in card.statements where bill.isOverdue(on: today) {
                reminders.append(
                    .init(
                        .payment, bill.id, "\(card.name) 账单已过还款日",
                        "\(bill.dueOn) 到期，仍有 \(Yuan.format(bill.remainingFen)) 未核销。", .statement(card.id, bill.id)))
            }
        }
        if let issue = book.plan.issue {
            if issue == .inconsistentDebt {
                issues.append(.init(.debt, today, "欠款与还款计划不一致", "请核对未还本金、账单与分期明细。", .plan))
            } else {
                reminders.append(.init(.debt, today, "资金计划暂时无法核对", "请检查待付款日期和还款安排。", .plan))
            }
        }
    }

    private mutating func differences(_ book: LedgerSnapshot, active: [LedgerEntry]) -> Set<String> {
        let records = Dictionary(grouping: book.balanceChecks, by: \.accountID)
        var paired = Set<String>()
        for account in book.balanceAccounts {
            guard let history = records[account.id], let check = history.first, check.needsReview else { continue }
            let target = Target.balance(account.id)
            let detail = check.remainingFen.map { "实际与账面仍差 \(Yuan.format($0))，已计入补录和撤销。" } ?? "请重新核对观察时点的余额。"
            issues.append(.init(.difference, account.id, "\(account.name) 核对有差额", detail, target))
            guard let delta = check.remainingFen, !(check.isAdjusted && delta == -check.differenceFen) else { continue }
            let since = history.dropFirst().first { $0.isAdjusted || $0.differenceFen == 0 }?.checkedAt
            let leads = BalanceSuggestion.candidates(
                account: account, differenceFen: delta, since: since, asOf: check.checkedAt,
                entries: active, inbox: book.imports)
            for lead in leads {
                let key = "\(account.id).\(lead.id)"
                switch lead.kind {
                case .missing, .combination:
                    let count = lead.evidenceIDs.count
                    reminders.append(
                        .init(.missing, key, "\(account.name) 可能漏记", "\(count) 笔待处理凭证与核对差额相符，先确认是否已经入账。", target))
                case .amountMismatch:
                    reminders.append(.init(.changedAmount, key, "同一流水金额有变化", "请核对 \(account.name) 的原记录与最新凭证。", target))
                case .duplicate:
                    let entries = active.filter { lead.entryIDs.contains($0.id) }
                    guard entries.count == 2, entries.allSatisfy(Self.canCheckDuplicate),
                        paired.isDisjoint(with: lead.entryIDs), let entry = entries.first
                    else { continue }
                    paired.formUnion(lead.entryIDs)
                    reminders.append(
                        .init(.duplicate, key, "两笔消费可能重复", "\(entry.businessDay) 同一商户两笔相近消费与核对差额相符。", target))
                }
            }
        }
        return paired
    }

    private static func canCheckDuplicate(_ entry: LedgerEntry) -> Bool {
        entry.kind == .expense && !entry.historical && !entry.hasExpenseArrangement
            && entry.refundedFen == 0 && !entry.fundLinked && entry.linkedBill == nil && entry.linkedWish == nil
            && entry.financedPlanID == nil
    }

    private struct ManualKey: Hashable {
        let account: String
        let time: Date
        let amount: Int64
        let merchant: String
        let category: String?
        let project: String?
        let channel: String?
    }

    private mutating func journal(_ book: LedgerSnapshot, active: [LedgerEntry], paired: Set<String>, today: String) {
        let indices = active.indices.lazy.filter { active[$0].kind == .expense }
        let purchases = Dictionary(uniqueKeysWithValues: indices.map { (active[$0].id, $0) })
        var refunds = [String: Int64]()
        for refund in active where refund.kind == .refund {
            guard let id = refund.originalExpenseID, let index = purchases[id],
                active[index].draft.accountID == refund.draft.accountID, active[index].businessDay <= refund.businessDay
            else {
                issues.append(.init(.refund, refund.id, "退款与原消费不符", "请核对退款账户、日期与原消费状态。", .entry(refund.id)))
                continue
            }
            refunds[id] = (try? sumFen(refunds[id, default: 0], refund.amountFen)) ?? -1
        }
        var manual = Set<ManualKey>()
        var reported = Set<ManualKey>()
        for entry in active where entry.kind == .expense {
            if entry.refundedFen != refunds[entry.id, default: 0] || entry.refundedFen > entry.amountFen {
                issues.append(.init(.refund, entry.id, "退款合计与消费不符", "请核对原消费和各笔未撤销的退款。", .entry(entry.id)))
            }
            let claims = entry.claims
            if !entry.expenseParts.isEmpty {
                // Closed shortfalls are already personal costs. Received funds
                // and still-open claims account for the rest of the principal.
                let accounted = try? claims.reduce(sumFen(entry.expenseFen, entry.refundedFen)) {
                    try sumFen($0, $1.receivedFen, $1.remainingFen)
                }
                if accounted != entry.amountFen {
                    issues.append(.init(.split, entry.id, "消费拆分与实付不一致", "请核对个人承担、已收回、待收回和退款金额。", .entry(entry.id)))
                }
            }
            for claim in claims where claim.remainingFen > 0 {
                guard let day = claim.dueOn, day < today else { continue }
                reminders.append(
                    .init(
                        .claim, claim.id, "\(claim.name) · \(claim.kind.title)已过预计回款日",
                        "预计 \(day) 收回，尚差 \(Yuan.format(claim.remainingFen))。", .entry(entry.id)))
            }
            // Without a measured difference require identical manual entries
            // down to the second. Two receipts are not two journal entries.
            guard Self.canCheckDuplicate(entry), !paired.contains(entry.id),
                book.imports.linked[entry.id]?.isEmpty != false,
                let memo = cleaned(entry.memo), memo != entry.channel, !entry.kind.categories.contains(memo),
                RuleSource.identified(memo, provider: .bank),
                !StatementSource.allCases.contains(where: { $0.name == memo })
            else { continue }
            let key = ManualKey(
                account: entry.draft.accountID, time: entry.occurredAt, amount: entry.amountFen, merchant: memo,
                category: entry.category, project: entry.classification?.projectID, channel: entry.channel)
            guard !manual.insert(key).inserted, reported.insert(key).inserted else { continue }
            let detail = "\(entry.businessDay) \(entry.accountName) 同一秒有相同备注和金额的消费，各 \(Yuan.format(entry.amountFen))。"
            let title = "\(entry.canonicalMerchant ?? memo) 可能重复记账"
            reminders.append(.init(.duplicate, entry.id, title, detail, .account(key.account)))
        }
        let spent = try? active.lazy.filter { $0.businessDay == today }.reduce(Int64(0)) {
            try sumFen($0, $1.expenseFen)
        }
        if spent != book.todayExpenseFen {
            issues.append(.init(.spending, today, "今日支出与流水不一致", "请核对个人实付、关联退款及还款中的利息和费用。", .today(today)))
        }
    }

    private mutating func outstanding(_ book: LedgerSnapshot, today: String) {
        let cutoff = CreditCycle.date(today, timeZone: .gmt).map {
            BusinessDay.local($0.addingTimeInterval(-30 * 86400), timeZone: .gmt)
        }
        var tracked = Set<String>()
        for item in book.fundItems where item.isOpen {
            if let bill = item.billID { tracked.insert(bill) }
            let overdue = item.isOverdue(on: today)
            guard overdue || (item.expectedOn == nil && item.businessDay <= (cutoff ?? "")) else { continue }
            let when = item.expectedOn.map { "预计 \($0)" } ?? "\(item.businessDay) 起已满 30 天"
            reminders.append(
                .init(
                    .fund, item.id, "\(item.merchant) · \(item.kind.title)待核对",
                    "\(when)，尚有 \(Yuan.format(item.remainingFen)) 未核销。", .funds(item.accountID)))
        }
        for bill in book.plan.bills where bill.dueOn < today && !tracked.contains(bill.id) {
            let detail = "\(bill.dueOn) 到期，请核对 \(Yuan.format(bill.amountFen)) 是否已付。"
            reminders.append(.init(.bill, bill.id, "\(bill.name) 已过付款日", detail, .plan))
        }
        for plan in book.financingPlans {
            guard let next = plan.nextPeriod, let due = next.dueOn, due < today else { continue }
            let title = plan.kind.isReceivable ? "已过收款日" : "已过还款日"
            reminders.append(
                .init(
                    .payment, plan.id, "\(plan.name) \(title)", "第 \(next.sequence) 期应于 \(due) 结算，请核对剩余款项。",
                    .financing(plan.id)))
        }
        for income in book.plannedIncomes where income.needsReview(on: today) {
            let note = income.candidateIDs.isEmpty ? "已过预计日期，请确认是否漏记。" : "有相符流水，请核对到账情况。"
            reminders.append(.init(.income, income.id, "\(income.name) 到账待确认", "\(income.dueOn) · \(note)", .plan))
        }
        let pending = book.imports.pending.filter { $0.isPending && !$0.hasActiveEntry }
        let returns = pending.count { $0.line.kind == .refund || $0.reason == .refundNotice }
        if returns > 0 {
            reminders.append(.init(.pending, "refund", "有 \(returns) 条退款凭证待核对", "请先核实原消费与到账记录，避免重复记入收入。", .imports))
        }
        if let cutoff {
            let old = pending.count { $0.line.day <= cutoff && $0.line.kind != .refund && $0.reason != .refundNotice }
            if old > 0 {
                reminders.append(.init(.pending, "old", "有 \(old) 条较早的凭证待核对", "交易已满 30 天，请确认是否已在其他渠道记账。", .imports))
            }
        }
    }
}
