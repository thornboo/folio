import Foundation
import Testing

@testable import folio

struct QuestionPeriodTests {
    private func check(
        _ question: String, on today: String, _ start: String, _ end: String, previous: [String]? = nil
    ) throws {
        let period = try #require(try QuestionPeriod.parse(question, today: today))
        #expect([period.start, period.end] == [start, end], "\(question)")
        if let previous {
            let prior = try period.previous(today: today)
            #expect([prior.start, prior.end] == previous, "\(question)")
        }
    }

    @Test func relativeDaysCrossYearsAndLeapDays() throws {
        try check("今天到账多少", on: "2025-01-01", "2025-01-01", "2025-01-01", previous: ["2024-12-31", "2024-12-31"])
        try check("昨天刷了多少花呗", on: "2024-03-01", "2024-02-29", "2024-02-29")
        try check("前天打车", on: "2025-01-01", "2024-12-30", "2024-12-30")
    }

    @Test func weeksStartOnMondayAndOnlyCompareElapsedDays() throws {
        try check("本周日均支出", on: "2025-01-01", "2024-12-30", "2025-01-01", previous: ["2024-12-23", "2024-12-25"])
        try check("这周", on: "2025-01-06", "2025-01-06", "2025-01-06", previous: ["2024-12-30", "2024-12-30"])
        try check("上周一共花了多少", on: "2025-01-01", "2024-12-23", "2024-12-29", previous: ["2024-12-16", "2024-12-22"])
    }

    @Test func calendarMonthsClampToTheShorterMonthAndCompareFullClosedMonths() throws {
        for phrase in ["本月以来", "这个月", "这月", "三月份", "今年3月", "2024年3月"] {
            try check(phrase, on: "2024-03-30", "2024-03-01", "2024-03-30", previous: ["2024-02-01", "2024-02-29"])
        }
        try check("上个月", on: "2024-03-12", "2024-02-01", "2024-02-29", previous: ["2024-01-01", "2024-01-31"])
        try check("本月", on: "2025-02-28", "2025-02-01", "2025-02-28", previous: ["2025-01-01", "2025-01-31"])
        try check("上月", on: "2025-01-08", "2024-12-01", "2024-12-31")
        try check("去年二月", on: "2025-01-08", "2024-02-01", "2024-02-29")
    }

    @Test func yearlyComparisonsUseCalendarDatesAcrossLeapYears() throws {
        try check("今年", on: "2024-02-29", "2024-01-01", "2024-02-29", previous: ["2023-01-01", "2023-02-28"])
        try check("今年", on: "2025-03-01", "2025-01-01", "2025-03-01", previous: ["2024-01-01", "2024-03-01"])
        try check("去年", on: "2025-03-01", "2024-01-01", "2024-12-31", previous: ["2023-01-01", "2023-12-31"])
    }

    @Test func rollingDaysUseAdjacentWindowsEvenWhenDatesCoincideWithACalendarMonth() throws {
        for phrase in ["近 7 天", "最近七天", "过去一周", "最近一个星期", "近７天"] {
            try check(phrase, on: "2025-01-03", "2024-12-28", "2025-01-03", previous: ["2024-12-21", "2024-12-27"])
        }
        for phrase in ["近一个月", "最近30天", "过去三十天"] {
            try check(phrase, on: "2024-03-30", "2024-03-01", "2024-03-30", previous: ["2024-01-31", "2024-02-29"])
        }
        try check("过去两周", on: "2025-01-03", "2024-12-21", "2025-01-03")
        try check("近三百六十六天", on: "2024-12-31", "2024-01-01", "2024-12-31")
    }

    @Test func explicitRangesIncludeBothEndpointsAndInheritOnlyMissingComponents() throws {
        let today = "2025-05-12"
        for phrase in ["2024年2月29号", "2024/2/29", "2024-02-29"] {
            try check(phrase, on: today, "2024-02-29", "2024-02-29")
        }
        try check("从去年2月28日至3月1日", on: today, "2024-02-28", "2024-03-01", previous: ["2024-02-25", "2024-02-27"])
        try check("4月1日到15日", on: today, "2025-04-01", "2025-04-15")
        try check("2024-12-31 ~ 2025-01-02", on: today, "2024-12-31", "2025-01-02")
        try check("本月3号至今", on: today, "2025-05-03", today)
        try check("今天到今天", on: today, today, today)
    }

    @Test func noDateHintDoesNotConsumeLedgerWordsOrLeakTheQueryIntoLabels() throws {
        for phrase in ["", "我在支付宝花了多少", "工资卡转账 300 元", "每月月供和日常周转", "信用卡尾号 1234", "还有几天发薪"] {
            #expect(try QuestionPeriod.parse(phrase, today: "2025-01-02") == nil)
            #expect(try QuestionPeriod.removingDates(from: phrase) == phrase)
        }
        let answer = try #require(try QuestionPeriod.parse("小店 A 近三十天共花多少钱", today: "2025-01-01"))
        #expect(answer.label == "近30天")
    }

    @Test func removingDatesKeepsOriginalNamesQualifiersAndRangeSeparators() throws {
        #expect(try QuestionPeriod.removingDates(from: "上周一共花了多少") == "一共花了多少")
        #expect(try QuestionPeriod.removingDates(from: "最近30天如何") == "如何")
        #expect(try QuestionPeriod.removingDates(from: "本月以来云闪付") == "以来云闪付")
        #expect(try QuestionPeriod.removingDates(from: "🍵 Ａ 店近 ３０ 天的消费") == "🍵 Ａ 店的消费")
        #expect(try QuestionPeriod.removingDates(from: "工资卡从3月1日到10日转出") == "工资卡从到转出")
    }

    @Test func invalidAmbiguousFutureOrOversizedPeriodsNeverFallBackToADefault() {
        for phrase in [
            "这月比上月", "今年和去年", "上周或本周", "昨天和今天", "近7天、近30天", "今天至", "近0天", "近-1天",
            "近1.5天", "近几天", "近367天", "过去53周", "过去13个月", "近999999999999999999999天",
            "明天", "下周", "下个月", "明年", "12月", "2025-03-20", "2026年2月", "3月1日到3月20日",
            "2024年13月", "2025年2月29日", "2025-02-30", "2024/01-01", "2025-03-01至2025-02-28",
            "2024-01-01至2025-01-01", "本月初", "上上个月", "上周三", "上季度",
        ] {
            #expect(throws: (any Error).self, "\(phrase)") {
                try QuestionPeriod.parse(phrase, today: "2025-03-19")
            }
        }
        #expect(throws: (any Error).self) { try QuestionPeriod.parse("本月", today: "2025-02-29") }
    }
}
