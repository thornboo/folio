import Foundation

/// A closed vocabulary, independent of the ledger and the local answer. Never
/// forward a substring of the question, even when it looks like a known word.
struct QuestionSketch: Sendable {
    let words: [String]

    private static let vocabulary: [(word: String, synonyms: [String])] = [
        ("支出", ["开销", "开支", "花费", "花销", "消费", "花了", "花掉", "花得", "花哪", "花在", "花到", "钱去哪", "钱都去哪", "吃掉"]),
        ("收入", ["赚了", "挣了", "进账", "入账", "收到", "挣到"]),
        ("收支", ["结余", "净额", "盈余", "收了多少花", "入不敷出"]),
        ("最大", ["最高", "最贵", "大额", "最狠"]),
        ("单笔", ["哪笔", "哪一笔", "一笔钱"]),
        ("商户", ["商家", "店家", "哪家", "哪些店", "花给谁"]),
        ("最多", ["最常", "最频繁", "排行", "排名", "排在前", "大头"]),
        ("小额", ["小钱", "小笔", "零碎", "零散", "小开销", "小消费", "小支出"]),
        ("退款", ["退回", "退了", "退钱", "退货", "返款"]),
        ("转账", ["互转", "转出", "转入", "转了", "划转"]),
        ("还款", ["还了", "还过", "偿还", "还钱"]),
        ("余额", ["资产", "手头", "账上", "卡里", "账户里", "总共还剩", "有多少钱"]),
        ("可支配", ["能花", "可花", "够花", "可用", "能用", "能撑", "够用", "够不够", "缺口", "会超支", "每天可以花"]),
        ("到期", ["待缴", "应付", "要付", "待付", "要交", "要还", "该还", "需还", "逾期", "月供", "账单日"]),
        ("负债", ["欠", "未还", "没还", "债务"]),
        ("储蓄", ["存款", "存钱", "存下", "存了", "攒下", "攒了", "预留", "攒钱"]),
        ("心愿", ["愿望", "想买", "买得起", "能不能买", "能买吗", "买了以后", "买完"]),
        ("待确认", ["待处理", "待核对", "待审核", "需确认", "未确认", "没确认", "疑似重复", "异常账单"]),
    ]

    // Apply the local question gate first. Be more conservative about ambiguous
    // commands when considering a request that could leave the device.
    private static let actions = [
        "记录一", "帮我记", "请记", "写账", "删", "调整", "设置", "保存", "开启", "关闭", "启用", "停用", "规则",
        "归到", "归入", "确认", "批量", "调用", "立即", "马上", "发起", "划给", "转到", "转账给", "汇款",
        "代付", "支付这", "请转", "请还", "请付", "帮我支付", "execute", "approve", "confirm", "undo",
    ]

    static func localOnly(_ text: String) -> Bool {
        text.utf8.count > 1024 || FundingQuestion.isPlanning(text)
            || BudgetQuestion.localOnly(QuestionTerms.normalized(text))
    }

    init?(_ text: String) {
        guard !Self.localOnly(text), !text.contains(where: \.isNewline),
            let terms = try? QuestionTerms(text)
        else { return nil }
        let letters = terms.text.filter(\.isLetter)
        let commands = ["待确认", "需确认", "未确认", "没确认"].reduce(letters) {
            $0.replacingOccurrences(of: $1, with: "")
        }
        guard !Self.actions.contains(where: { commands.contains($0) }) else { return nil }
        let compact = terms.text.filter { $0.isLetter || $0.isNumber }
        let amount = #"(转账|还款|还钱|转出|转入|退款|存入|存款|存钱|支付|付款)[0-9一二两三四五六七八九十百千]"#
        guard compact.range(of: amount, options: .regularExpression) == nil else { return nil }
        let matches = Self.vocabulary.compactMap { word, synonyms in
            letters.contains(word) || synonyms.contains(where: { letters.contains($0) }) ? word : nil
        }
        guard (1...6).contains(matches.count) else { return nil }
        words = matches
    }
}
