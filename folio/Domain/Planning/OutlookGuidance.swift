import Foundation

extension CashOutlook {
    /// The assistant can explain or rank a finding. Its dates, amounts and
    /// stress test always come from the same ledger as the open forecast.
    func suggestions(for snapshot: LedgerSnapshot) -> [String] {
        var advice: [String] = []
        if let day = timeline.first(where: { $0.lowCashFen < 0 }) {
            advice.append(
                "请在 \(day.id) 扣款前补足 \(Yuan.format(-day.lowCashFen))。期间现金缺口最高 \(Yuan.format(cashGapFen))，优先核对可以改期的待付。")
        } else if let day = firstBudgetGapDay {
            advice.append("\(day) 起会动用预留，最多差 \(Yuan.format(budgetGapFen))。先暂停新增心愿或储蓄预留，核对本期安排。")
        }
        if let payer = payerGaps.first {
            advice.append(
                "\(payer.firstShortDay) 前检查\(payer.name)的余额，该账户最多差 \(Yuan.format(payer.amountFen))。调入资金前先核对其他卡的待付。")
        }
        if let day = firstGapWithoutReceipts, firstCashGapDay == nil {
            advice.append("若预计收入都推迟到这段时间之后，现有现金到 \(day) 就不够用。请提前核实到账时间，再安排大额消费。")
        }
        if let start = peakStart, let end = peakEnd {
            var message = "\(start) 至 \(end) 应还 \(Yuan.format(peakRepaymentFen))，请提前核对扣款账户。"
            if regularIncomeFen > 0 && repaymentsFen > regularIncomeFen {
                message += "这 \(days) 天应还款比预计固定收入多 \(Yuan.format(repaymentsFen - regularIncomeFen))。"
            }
            advice.append(message)
        }
        if let stress = spendingStress(snapshot) {
            advice.append(stress)
        } else if let limit = flexibleLimit(snapshot) {
            advice.append("按本期已到账资金和后续扣款安排，建议把生活费之外的开销控制在每天 \(Yuan.format(limit)) 以内。")
        }
        if unconfirmedIncomeCount > 0 {
            advice.append("请先核对 \(unconfirmedIncomeCount) 笔到期或疑似到账的收入。已记过的直接关联流水。")
        }
        if !snapshot.imports.pending.isEmpty {
            advice.append("还有 \(snapshot.imports.pending.count) 笔导入记录待确认，请核对后再安排余款。")
        }
        if livingCostFen == nil {
            advice.append("尚未设置生活费。请在计划设置里填写每日或每月生活费，再判断剩余资金是否够用。")
        }
        if advice.isEmpty, let next = timeline.first(where: { $0.events.contains(where: \.isReceipt) }) {
            advice.append("预计下一笔收入在 \(next.id) 到账。在此之前，按首页已到账的可支配金额安排日常开销。")
        }
        if advice.isEmpty {
            advice.append("按已登记的收支和生活费，未来 \(days) 天余款可以覆盖当前预留。新增大额支出前可先试算购买影响。")
        }
        return advice
    }

    /// Without receipts, payments only reduce room or release an equal
    /// reserve. The final day is the tightest bound for that scenario.
    private func flexibleLimit(_ snapshot: LedgerSnapshot) -> Int64? {
        let plan = snapshot.plan
        guard let available = plan.projection?.availableToAllocateFen, available > 0,
            plan.gaps.isEmpty, payerGaps.isEmpty, budgetGapFen == 0, snapshot.imports.pending.isEmpty,
            unconfirmedIncomeCount == 0, !pressureHigh, firstGapWithoutReceipts == nil
        else { return nil }
        let room = max(0, closingWithoutReceiptsFen) - protectedFen
        let limit = min(available, room) / Int64(plan.window.days)
        return limit > 0 ? limit : nil
    }

    /// Compare against observed daily spending without charging the living
    /// floor twice. This is a separate sensitivity check, never a budget edit.
    private func spendingStress(_ snapshot: LedgerSnapshot) -> String? {
        guard
            let pace = try? SpendingPace(
                entries: snapshot.entries, today: snapshot.plan.window.today,
                limitFen: Int64(SmallSpending.defaultLimit)),
            let daily = pace.dailyFen
        else { return nil }
        var extra: Int64 = 0
        var first: String?
        var peak: Int64 = 0
        for day in timeline {
            let alreadySpent = day.id == snapshot.plan.window.today ? pace.todayFen : 0
            let aboveFloor = max(0, max(0, daily - alreadySpent) - day.livingFen)
            guard let next = try? sumFen(extra, aboveFloor) else { return nil }
            extra = next
            let (room, overflow) = day.lowBudgetFen.subtractingReportingOverflow(extra)
            guard !overflow, room != .min else { return nil }
            if room < 0 {
                first = first ?? day.id
                peak = max(peak, -room)
            }
        }
        guard let first, peak > budgetGapFen else { return nil }
        let focus = pace.topCategory.map { "可先复查「\($0)」支出。" } ?? ""
        return "按过去 \(pace.days) 天已记的日均 \(Yuan.format(daily)) 试算，\(first) 起预算不足，最多差 \(Yuan.format(peak))。\(focus)"
    }
}
