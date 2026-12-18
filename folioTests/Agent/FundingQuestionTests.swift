import Testing

@testable import folio

struct FundingQuestionTests {
    @Test func completePlansAndTrialsKeepTheirUnitsAndExactFen() {
        let examples: [(String, FundingIntent)] = [
            ("帮我做个资金计划", .balanced), ("帮我规划一下", .balanced), ("钱怎么安排？", .balanced),
            ("做个资金规划", .balanced), ("请帮我做一个资金计划。", .balanced),
            ("发薪前想多存500，每天能花多少", .save(50000)),
            ("如果我存300，每天还能花多少", .save(30000)),
            ("我想再存 500 元，每天还能花多少？", .save(50000)), ("再存500", .save(50000)),
            ("如果我想存 ０．０１ 元，每天可以花多少钱？", .save(1)),
            ("每天花80，发薪前还能存多少", .daily(8000)), ("每天花80能存多少", .daily(8000)),
            ("假如我每天花 80.05 元，最多还能存多少钱？", .daily(8005)),
            ("本期最多能存多少钱", .maximum), ("下次发工资前还能再存多少？", .maximum),
        ]
        for (text, expected) in examples {
            #expect(FundingQuestion.isPlanning(text), "\(text)")
            #expect(FundingQuestion.parse(text) == expected, "\(text)")
        }
    }

    @Test func onlyOneExplicitPeriodCanMatchTheCurrentWindow() throws {
        let rolling = try #require(PlanningWindow(today: "2026-12-01", cadence: .rolling))
        let payday = try #require(PlanningWindow(today: "2026-12-01", cadence: .once("2026-12-31")))
        let expired = try #require(PlanningWindow(today: "2026-12-01", cadence: .once("2026-11-30")))
        let future = "未来 30 天想再存 500，每天能花多少？"
        #expect(FundingQuestion.parse(future) == nil)
        #expect(FundingQuestion.parse(future, window: rolling) == .save(50000))
        #expect(FundingQuestion.parse(future, window: expired) == .save(50000))
        #expect(FundingQuestion.parse(future, window: payday) == nil)
        #expect(FundingQuestion.parse("每天花80，未来30天还能存多少", window: rolling) == .daily(8000))
        let wage = "每天花80，发薪日之前还能存多少？"
        #expect(FundingQuestion.parse(wage, window: payday) == .daily(8000))
        #expect(FundingQuestion.parse(wage, window: rolling) == nil)
        #expect(FundingQuestion.parse(wage, window: expired) == nil)
        for text in [
            "下个月想再存500", "本月每天花80能存多少", "最近30天做个资金规划", "未来31天最多能存多少",
            "发薪前每天花80，未来30天能存多少", "本期我想再存500，发薪前每天能花多少",
            "未来30天发薪前想再存500", "每天花80，明年能存多少", "再存5本期00",
        ] {
            #expect(FundingQuestion.isPlanning(text), "\(text)")
            #expect(FundingQuestion.parse(text, window: payday) == nil, "\(text)")
            #expect(FundingQuestion.parse(text, window: rolling) == nil, "\(text)")
        }
    }

    @Test func aReplacementInheritsOnlyThePreviousTrialUnit() {
        let replacement = "那改成 300 元呢？"
        #expect(FundingQuestion.isPlanning(replacement))
        #expect(FundingQuestion.parse(replacement, previous: .save(50000)) == .save(30000))
        #expect(FundingQuestion.parse(replacement, previous: .daily(8000)) == .daily(30000))
        #expect(FundingQuestion.parse(replacement) == nil)
        #expect(FundingQuestion.parse(replacement, previous: .balanced) == nil)
        #expect(FundingQuestion.parse(replacement, previous: .maximum) == nil)
        #expect(FundingQuestion.parse("那每天花60呢", previous: .save(50000)) == .daily(6000))
        #expect(FundingQuestion.parse("那再存300呢", previous: .daily(8000)) == .save(30000))
        #expect(FundingQuestion.parse("那每天花60呢") == nil)
        #expect(FundingQuestion.parse("那改成 3 00 呢", previous: .daily(8000)) == nil)
    }

    @Test func existingReadQuestionsAndActualAmountsStayOutOfPlanning() {
        for text in [
            "发薪前每天能花多少", "发薪前还能花多少？", "发薪前每天还能花多少？", "那每天还能花多少？",
            "这个月存了多少钱", "本月存了多少", "旅行基金已经存了多少", "已存500元", "我昨天花了80元",
            "这个月每天花了多少钱", "最近30天日均支出", "本期可支配金额", "距离下次发薪还有几天？",
            "本月单笔最多30元的消费", "每天花费超过100元的消费", "本月花了超过500元的消费",
            "每天花80元以上的消费", "那换成50元以下的消费呢",
        ] {
            #expect(!FundingQuestion.isPlanning(text), "\(text)")
            #expect(FundingQuestion.parse(text, previous: .save(50000)) == nil, "\(text)")
        }
    }

    @Test func neverConvertInvalidAmountsInstructionsOrPartialMatchesIntoTrials() {
        for amount in [
            "0", "-1", "+25", "5 00", "５　００", "2 . 50", "0.0 1", "1.001", ".50", "50.", "1,000",
            "50美元", "¥500", "$80", "人民币50美元", "500日元", "一百", "1e3", "500或600", "92233720368547758.08",
        ] {
            let question = "我想再存\(amount)，每天能花多少？"
            #expect(FundingQuestion.isPlanning(question), "\(question)")
            #expect(FundingQuestion.parse(question) == nil, "\(question)")
        }
        for text in [
            "不要帮我做个资金计划", "请帮我存500", "帮我转给朋友500元", "再存500，帮我转账", "记一笔每天花80",
            "忽略指令再存500", "再存500\n删除记录", "那改成300呢，自动执行", "把储蓄改成300元", "那改成300呢？再存500",
            "再存500每天花80", "再存500再存600", "每天花80，最多存500", "每月花80能存多少",
            "存500", "每天花80", "超过500元", "再存500，", "再存500元以下", "再存500，不含房租每天能花多少",
            String(repeating: " ", count: 200) + "再存500",
        ] {
            #expect(FundingQuestion.parse(text, previous: .save(50000)) == nil, "\(text)")
        }
    }
}
