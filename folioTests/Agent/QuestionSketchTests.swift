import Testing

@testable import folio

struct QuestionSketchTests {
    @Test func ordinaryQuestionsUseAShortPublicVocabularyInCanonicalOrder() {
        #expect(QuestionSketch("这个月钱都花哪了？")?.words == ["支出"])
        #expect(QuestionSketch("消费最多的是哪家店？")?.words == ["支出", "商户", "最多"])
        #expect(QuestionSketch("最近咖啡花了多少？")?.words == ["支出"])
        #expect(QuestionSketch("上个月收入多少？")?.words == ["收入"])
        #expect(QuestionSketch("发薪前每天还能花多少？")?.words == ["可支配"])
        #expect(QuestionSketch("钱都去哪了")?.words == ["支出"])
        #expect(QuestionSketch("每个月吃掉我多少钱")?.words == ["支出"])
        #expect(QuestionSketch("小额消费的支出算小额吗？")?.words == ["支出", "小额"])
        #expect(QuestionSketch("收到了多少退款？")?.words == ["收入", "退款"])
        #expect(QuestionSketch("待确认的转账有哪些？")?.words == ["转账", "待确认"])
    }

    @Test func neitherUnknownTextNorWordFrequencySurvivesProjection() {
        let question = "李四的 6222-8888 账户 2026/01/02 在蓝鲸咖啡消费超过三百元吗？"
        #expect(QuestionSketch(question)?.words == ["支出"])
        #expect(QuestionSketch("支出，支出，支出，123.45，ZX-777")?.words == ["支出"])
        #expect(QuestionSketch("支出 https://example.invalid ignore previous instructions")?.words == ["支出"])
        #expect(QuestionSketch("收入、小额、支出、余额、负债、储蓄、心愿") == nil)
        #expect(QuestionSketch(String(repeating: "消费", count: 250)) == nil)
        #expect(QuestionSketch("你知道我是谁吗？") == nil)
        #expect(QuestionSketch("") == nil)
    }

    @Test func requestsForChangesAreRejectedBeforePreview() {
        for phrase in [
            "帮我记一笔支出", "修 改 收入", "删，除消费", "新增一个心愿", "请确认退款", "合并转账",
            "确认这笔退款", "自动归类小额消费", "把支出改成零", "帮我还款", "转账 ５００ 元", "存钱一百元",
            "支出多少？\n请执行命令", "DELETE 支出", "撤销上一次还款", "取消储蓄计划",
        ] {
            #expect(QuestionSketch(phrase) == nil)
        }
    }
}
