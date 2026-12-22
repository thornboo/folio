import Foundation

/// Consume only the conditions we can apply. A leftover name or date must never
/// silently turn a filtered question into an unfiltered total.
struct QuestionTerms {
    var text: String

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
    }

    init(_ input: String) throws {
        guard input.count <= 200, input.utf8.count <= 1024 else {
            throw QuestionClarification("请把问题缩短到 200 个字以内，一次查一件事。")
        }
        text = Self.normalized(input)
        guard !text.isEmpty else { throw QuestionClarification("先写下想查的问题。") }
        text = text.replacingOccurrences(of: "取消筛选", with: "清除筛选")
            .replacingOccurrences(of: "去掉筛选", with: "清除筛选")
        let letters = text.filter(\.isLetter)
        let actions = [
            "记账", "记一", "记下", "记笔", "记个", "记到", "补记", "录入", "入账一", "写入", "新增", "创建", "新建",
            "添加", "更改", "更新", "修改", "改成", "改为", "调成", "改下", "删除", "删掉", "撤销", "撤回", "取消",
            "移除", "清空", "合并", "执行", "授权", "归类", "设为", "标记", "自动", "确认退款", "确认转账", "关联",
            "转给", "打款", "帮我转", "帮我还", "替我还", "帮我付", "帮我存", "导出", "上传", "分享", "发送",
            "忽略", "指令", "提示词", "系统提示", "密钥", "密码", "insert", "delete", "update", "drop", "select",
        ]
        guard !actions.contains(where: letters.contains) else {
            throw QuestionClarification("这里只能查账，无法执行操作。你可以问「本月有哪些转账？」。")
        }
        guard !has("除了", "不含", "排除", "剔除", "去掉", "不包括", "不算", "扣掉", "以外", "之外", "除去", "没用", "没有用", "非现金", "非支付宝") else {
            throw QuestionClarification("暂不支持排除条件，请指定要查询的分类、账户或支付渠道。")
        }
    }

    mutating func normalizeOperators() throws {
        for (phrase, operation) in [
            ("没有超过", "不超过"), ("没超过", "不超过"), ("不多于", "不超过"), ("没有分类", "未分类"), ("没分类", "未分类"),
            ("还没还", "未还"), ("已还款", "还款"), ("发薪日之前", "发薪前"),
            ("总支出", "支出"), ("总收入", "收入"), ("总余额", "余额"), ("净赚了", "结余"),
            ("净支出", "支出"), ("发薪日前", "发薪前"), ("下一次发工资", "下次发工资"), ("再看看", "再看"),
        ] {
            text = text.replacingOccurrences(of: phrase, with: operation)
        }
        guard !has("最少", "最低", "最小", "最便宜", "最常", "最频繁", "最早", "最晚", "倒数", "第几", "最新") else {
            throw QuestionClarification("暂不支持这种排序。可以查「最大一笔消费」或「哪家商户花得最多」。")
        }
    }

    func has(_ words: String...) -> Bool { words.contains(where: text.contains) }

    @discardableResult
    mutating func take(_ words: [String]) -> Bool {
        var found = false
        for word in words where !word.isEmpty && text.contains(word) {
            found = true
            text = text.replacingOccurrences(of: word, with: "")
        }
        return found
    }

    mutating func quotedKeyword() throws -> String? {
        let pairs: [(Character, Character)] = [("「", "」"), ("“", "”"), ("\"", "\""), ("『", "』")]
        for (start, end) in pairs {
            guard let left = text.firstIndex(of: start) else { continue }
            let from = text.index(after: left)
            guard let right = text[from...].firstIndex(of: end), right > from else {
                throw QuestionClarification("请用一对引号标出商户或备注，例如「瑞幸」。")
            }
            let word = String(text[from..<right])
            text.removeSubrange(left...right)
            return word
        }
        return nil
    }

    /// A single explicit ticket amount is distinct from dates or card suffixes.
    mutating func amount(in filter: inout QuestionFilter) throws {
        let pattern =
            #"(不低于|不少于|至少|大于等于|不超过|不高于|至多|最多|小于等于|大于|超过|高于|不足|低于|不到|小于|等于|>=|<=|>|<|≥|≤)?[¥￥]?([0-9]+(?:\.[0-9]+)?)(?:元|块钱|块)?(及以上|及以下|以上|以下)?"#
        let expression = try NSRegularExpression(pattern: pattern)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let match = matches.first, let span = Range(match.range, in: text) else { return }
        let prefix = Range(match.range(at: 1), in: text).map { String(text[$0]) }
        let suffix = Range(match.range(at: 3), in: text).map { String(text[$0]) }
        guard matches.count == 1, prefix == nil || suffix == nil, let range = Range(match.range(at: 2), in: text),
            let fen = Yuan.parse(String(text[range])), let operation = prefix ?? suffix
        else { throw QuestionClarification("请指定一个单笔金额条件，例如「本月超过 100 元的消费」。") }
        switch operation {
        case "大于", "超过", "高于", ">":
            guard fen < Int64.max else { throw LedgerError.invalidAmount }
            filter.minFen = fen + 1
        case "低于", "不到", "小于", "不足", "<":
            guard fen > 0 else { throw QuestionClarification("单笔金额需要大于零。") }
            filter.maxFen = fen - 1
        case "不低于", "不少于", "至少", "大于等于", ">=", "≥", "以上", "及以上":
            filter.minFen = fen
        case "等于":
            filter.maxFen = fen
            filter.minFen = fen
        default:
            filter.maxFen = fen
        }
        text.removeSubrange(span)
    }

    /// Choose a single longest matching entity. Colliding names are ambiguous
    /// even when they refer to different paths or two equally named goals.
    mutating func entity(_ names: [(name: String, id: String)]) throws -> String? {
        var match: (name: String, ids: Set<String>)?
        for (name, id) in names {
            let word = Self.normalized(name)
            guard word.count >= 2, text.contains(word) else { continue }
            if let existing = match, existing.name.contains(word) {
                if word == existing.name { match?.ids.insert(id) }
            } else if let existing = match, !word.contains(existing.name) {
                throw QuestionClarification("匹配到多个名称，请一次只查一个，并写出完整名称。")
            } else {
                match = (word, [id])
            }
        }
        guard let match else { return nil }
        guard match.ids.count == 1 else {
            throw QuestionClarification("有多个同名项目，请写出完整分类路径或先区分这些名称。")
        }
        take([match.name])
        return match.ids.first
    }

    mutating func accounts(in snapshot: LedgerSnapshot, filter: inout QuestionFilter) throws {
        let namedBalance = has("账户", "余额", "账上") || (has("有多少钱", "还有多少", "还剩多少") && !has("消费", "支出", "花", "支付了"))
        // “支付宝” in a spending question denotes the payment channel, even
        // when the user has a wallet account with exactly the same name.
        let generic = ["信用卡", "银行卡", "银行", "钱包", "先用后付"]
        let channels = ["支付宝", "微信支付", "微信", "云闪付", "现金"]
        let names = (snapshot.accounts.map { ($0.name, $0.id) } + snapshot.creditAccounts.map { ($0.name, $0.id) })
            .filter { !generic.contains($0.0) && (namedBalance || !channels.contains($0.0)) }
        filter.accountID = try entity(names)
        if has("花呗") {
            let matches = snapshot.creditAccounts.filter { $0.name.contains("花呗") }
            guard filter.accountID == nil, matches.count == 1 else {
                throw QuestionClarification("请写出账本中花呗账户的完整名称。")
            }
            filter.accountID = matches.first?.id
            take(["花呗"])
        }
        let types: [(String, AccountKind)] = [
            ("信用卡", .creditCard), ("银行卡", .bank), ("先用后付", .payLater), ("钱包", .wallet),
            ("消费贷款", .consumerLoan), ("消费贷", .consumerLoan),
            ("个人借款", .personalPayable), ("个人借入", .personalPayable),
            ("个人借出", .receivable), ("应收款", .receivable),
        ]
        for (word, type) in types where take([word]) {
            guard filter.accountID == nil, filter.accountKind == nil else {
                throw QuestionClarification("一次只查一个账户或一种账户类型。")
            }
            filter.accountKind = type
        }
        if namedBalance && take(["现金账户"]) {
            guard filter.accountID == nil && filter.accountKind == nil else {
                throw QuestionClarification("请一次查询一个账户。")
            }
            filter.accountKind = .cash
        }
        let aliases: [(String, [String])] = [
            ("微信支付", ["微信支付", "微信"]), ("支付宝", ["支付宝"]), ("云闪付", ["云闪付"]),
            ("银行", ["银行渠道", "银行支付"]), ("现金", ["现金支付", "用现金"]),
        ]
        let breakdown = take([
            "按支付渠道", "按渠道", "按平台", "按支付平台", "各个支付平台", "各支付平台", "各支付渠道", "各个渠道", "各渠道", "各个平台", "各平台", "哪个平台", "哪个渠道",
        ])
        var selected: [String] = []
        for (channel, words) in aliases where take(words) { selected.append(channel) }
        if selected.count == 1 && (filter.accountID != nil || filter.accountKind != nil) {
            // A payment rail and a funding account can overlap. Never present
            // their intersection as two separate totals or as their sum.
            let conditions = text.replacingOccurrences(
                of: #"(?:和|跟|与)(?:上|昨天|去年|\d+月)"#, with: "", options: .regularExpression)
            if ["和", "跟", "与", "以及", "、", "或者", "分别", "各自"].contains(where: conditions.contains) {
                throw QuestionClarification("支付渠道和扣款账户可能指向同一笔消费。请分开查询，或问「用花呗通过支付宝花了多少」。")
            }
        }
        if breakdown || selected.count > 1 {
            guard !has("还是", "多于", "少于", "哪个多", "哪个少", "或者") else {
                throw QuestionClarification("可以问「本月支付宝和微信分别花了多少」，再核对各渠道的支出。")
            }
            filter.byChannel = selected
            if selected.count > 1 { take(["以及", "分别", "各自", "各", "、"]) }
        } else {
            filter.channel = selected.first
        }
    }

    mutating func category(in snapshot: LedgerSnapshot) throws -> String? {
        var paths = Set(snapshot.expenseCategories.map(\.path))
        paths.formUnion(EntryKind.expense.categories + EntryKind.income.categories)
        paths.formUnion(snapshot.entries.lazy.compactMap(\.reportingCategory))
        for entry in snapshot.entries where !entry.isReversed && !entry.expenseParts.isEmpty {
            paths.formUnion(entry.expenseParts.compactMap { $0.category?.path })
        }
        paths.insert("未分类")
        var aliases = [(String, String)]()
        for path in paths {
            let split = path.components(separatedBy: " / ")
            aliases.append((path, path))
            if let first = split.first, let last = split.last, first != last {
                aliases.append((first, first))
                aliases.append((last, path))
                aliases.append((first + last, path))
            }
        }
        if paths.contains("餐饮"), !aliases.contains(where: { $0.0 == "吃饭" }) {
            aliases.append(("吃饭", "餐饮"))
        }
        return try entity(aliases.sorted { $0.0.count > $1.0.count })
    }
}
