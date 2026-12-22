import Foundation

/// A descriptive estimate from one CNY ledger, never a confirmed living-cost floor.
struct SpendingPace: Sendable, Equatable {
    let startDay: String
    let days: Int
    let activeDays: Int
    let expenseCount: Int
    let totalFen: Int64
    let todayFen: Int64
    let topCategory: String?
    let categoryFen: Int64
    let frequentMerchant: String?
    let merchantCount: Int
    let merchantFen: Int64

    var dailyFen: Int64? {
        guard days >= 7, activeDays >= 3 else { return nil }
        let divisor = Int64(days)
        return totalFen / divisor + (totalFen % divisor == 0 ? 0 : 1)
    }

    init(entries: [LedgerEntry], today: String, limitFen: Int64) throws {
        guard limitFen > 0 else { throw LedgerError.invalidAmount }
        guard let end = CreditCycle.date(today, timeZone: .gmt) else { throw LedgerError.invalidDate }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Match only complete business-day labels, regardless of the device's current time zone.
        var ages: [String: Int] = [:]
        for age in 1...30 {
            guard let date = calendar.date(byAdding: .day, value: -age, to: end) else {
                throw LedgerError.invalidDate
            }
            guard calendar.component(.era, from: date) == 1 else { break }
            ages[BusinessDay.local(date, timeZone: .gmt)] = age
        }

        var active = Set<String>()
        var count = 0
        var total: Int64 = 0
        var todayTotal: Int64 = 0
        var categories: [String: Int64] = [:]
        var merchants: [String: (count: Int, fen: Int64)] = [:]
        for entry in entries {
            guard entry.kind == .expense, !entry.isReversed, !entry.historical,
                entry.linkedBill == nil, entry.linkedWish == nil, entry.financedPlanID == nil,
                entry.businessDay == today || ages[entry.businessDay] != nil
            else { continue }
            guard entry.refundedFen >= 0, entry.refundedFen <= entry.amountFen else {
                throw LedgerError.invalidAmount
            }
            let net = entry.expenseFen
            guard net > 0 else { continue }
            if entry.businessDay == today {
                todayTotal = try sumFen(todayTotal, net)
                continue
            }
            active.insert(entry.businessDay)
            count += 1
            total = try sumFen(total, net)
            for (category, amount) in entry.categoryTotals(primary: true) {
                categories[category] = try sumFen(categories[category, default: 0], amount)
            }

            // A partial refund changes the net amount, never the original small-ticket threshold.
            guard entry.amountFen <= limitFen, let name = entry.merchantName,
                name != cleaned(entry.channel), !Self.genericNames.contains(name),
                !name.contains(where: { "*＊•●…".contains($0) })
            else { continue }
            let group = merchants[name, default: (0, 0)]
            merchants[name] = (group.count + 1, try sumFen(group.fen, net))
        }

        // From the first qualifying purchase through yesterday, gaps count as zero recorded spending.
        startDay = active.min() ?? today
        days = ages[startDay] ?? 0
        activeDays = active.count
        expenseCount = count
        totalFen = total
        todayFen = todayTotal
        let category = categories.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }
        topCategory = category?.key
        categoryFen = category?.value ?? 0
        let merchant = merchants.lazy.filter { $0.value.count >= 2 }.max { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
            return lhs.value.fen == rhs.value.fen ? lhs.key > rhs.key : lhs.value.fen < rhs.value.fen
        }
        frequentMerchant = merchant?.key
        merchantCount = merchant?.value.count ?? 0
        merchantFen = merchant?.value.fen ?? 0
    }

    private static let genericNames = Set(StatementSource.allCases.map(\.name)).union([
        "微信", "支付宝支付", "银联云闪付", "银联", "现金", "银行卡", "信用卡", "支出", "消费",
        "商户", "商家", "未知商户", "未知商家", "未识别商户", "未命名商户",
        "未分类", "其他", "未知", "未命名", "无备注", "未备注",
    ])
}
