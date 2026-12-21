import Testing

@testable import folio

struct SpokenExpenseTests {
    @Test func prefillsOnlyTheExplicitChannelAndExpense() throws {
        for (text, fen, memo, channel) in [
            ("午餐花了 28.50 元", 2850, "午餐", ""),
            ("支付宝买咖啡 19.9", 1990, "咖啡", "支付宝"),
            ("微信支付 12 元打车", 1200, "打车", "微信支付"),
            ("记一笔，用云闪付买早餐二十八元五角三分", 2853, "早餐", "云闪付"),
            ("现金 ０．０１ 元", 1, "", "现金"),
        ] {
            let draft = try #require(SpokenExpense(text))
            #expect(draft.amountFen == Int64(fen))
            #expect(draft.memo == memo)
            #expect(draft.channel == channel)
        }
    }

    @Test func rejectsPartialAmountsAndOtherTransactions() {
        for text in [
            "", "咖啡", "午餐 0", "咖啡 −5", "2.999 元", "5 00", "5支付宝12", "9999999999999999999999",
            "餐费一百五元", "15.5元五角", "拿铁 15 元，打车 25 元", "支付宝或微信 20 元", "咖啡 5 美元",
            "微信转账 100 元", "工资到账 5000", "花呗还款 200", "退款 20", "午餐\n12 元",
        ] {
            #expect(SpokenExpense(text) == nil)
        }
    }
}
