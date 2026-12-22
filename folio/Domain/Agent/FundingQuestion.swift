import Foundation

/// Local, read-only trials. A planning hint can suppress a model preview, but
/// only a complete question with a compatible horizon can produce an intent.
enum FundingQuestion {
    static func isPlanning(_ text: String) -> Bool {
        guard text.utf8.count <= 1024 else { return false }
        let words = QuestionTerms.normalized(text)
        if OutlookQuestion.hasHorizon(words) { return true }
        if words.contains(/资金(?:计划|规划|安排)|钱怎么(?:安排|分配|规划)|帮我规划|规划一下|做个规划/)
            || words.contains(/(?:能|可以|可)(?:再|多)?(?:存|攒)(?:入|下)?多少|(?:想|再|多|打算|计划)(?:存|攒)(?!了)/)
            || words.contains(/(?:存|攒).*(?:每天|每日|一天)还?(?:能|可以|可)花/)
        {
            return true
        }
        guard !words.contains(/(?:以上|以下)/) else { return false }
        return words.contains(/(?:每天花|每日花|一天花|那改成|那改为|那换成)[¥$+\-.0-9零一二两三四五六七八九十百千万]/)
    }

    static func parse(_ text: String, previous: FundingIntent? = nil) -> FundingIntent? {
        parse(text, previous: previous, window: nil)
    }

    static func parse(_ text: String, previous: FundingIntent? = nil, window: PlanningWindow?) -> FundingIntent? {
        // Check before QuestionTerms folds whitespace: "5 00" must not become 500.
        guard text.utf8.count <= 1024, text.count <= 200, !text.contains(where: \.isNewline),
            !text.contains(/[0-9０-９.．]\s+[0-9０-９.．]/)
        else { return nil }

        // “改成” is otherwise an action. This one complete follow-up can only
        // replace a previous trial amount, never a setting or a ledger entry.
        if let previous,
            let change = QuestionTerms.normalized(text).wholeMatch(
                of: /那(?:改成|改为|换成)([0-9]+(?:\.[0-9]{1,2})?)(?:元|块钱|块)?呢[?。]?/),
            let fen = Yuan.parse(String(change.1)), fen > 0
        {
            switch previous {
            case .save: return .save(fen)
            case .daily: return .daily(fen)
            case .balanced, .maximum: return nil
            }
        }

        guard var question = (try? QuestionTerms(text))?.text else { return nil }
        if question.last == "?" || question.last == "。" { question.removeLast() }
        if question.last == "呢" { question.removeLast() }
        let followUp = question.hasPrefix("那")
        if followUp {
            guard previous != nil else { return nil }
            question.removeFirst()
        }

        let period = takePeriod(&question)
        guard matches(period, window) else { return nil }
        if question.wholeMatch(of: /请?(?:帮我)?(?:做(?:一?个)?资金(?:计划|规划)|规划一下|钱怎么(?:安排|分配|规划))/) != nil {
            return .balanced
        }
        if asksSavings(question) { return .maximum }

        guard let amount = question.firstMatch(of: /([0-9]+(?:\.[0-9]{1,2})?)(?:元|块钱|块)?/),
            let fen = Yuan.parse(String(amount.1)), fen > 0
        else { return nil }
        let prefix = question[..<amount.range.lowerBound]
        var tail = String(question[amount.range.upperBound...])
        if !tail.isEmpty {
            if tail.first == "," { tail.removeFirst() }
            let second = takePeriod(&tail)
            guard !tail.isEmpty, period == nil || second == nil, matches(second, window) else { return nil }
        }

        if let saving = prefix.wholeMatch(of: /(?:如果|假如)?我?(想(?:再|多)?|再|多)?(?:存|攒)/) {
            if tail.isEmpty { return saving.1 == nil ? nil : .save(fen) }
            guard tail.wholeMatch(of: /(?:每天|每日|一天)还?(?:能|可以|可)花多少(?:钱|元)?/) != nil else { return nil }
            return .save(fen)
        }
        if prefix.wholeMatch(of: /(?:如果|假如)?我?(?:每天|每日|一天)花/) != nil,
            (followUp && tail.isEmpty) || asksSavings(tail)
        {
            return .daily(fen)
        }
        return nil
    }

    private static func asksSavings(_ text: String) -> Bool {
        text.wholeMatch(of: /我?(?:最多)?还?(?:能|可以|可)(?:再|多)?(?:存|攒)(?:下)?多少(?:钱|元)?/) != nil
    }

    private static func takePeriod(_ text: inout String) -> String? {
        guard
            let match = text.prefixMatch(
                of: /本期|(?:下次|下一次)?(?:发薪日?|发工资)(?:之)?前|工资到账前|(?:未来|接下来|滚动)30天/)
        else { return nil }
        text.removeSubrange(match.range)
        return String(match.0)
    }

    private static func matches(_ period: String?, _ window: PlanningWindow?) -> Bool {
        guard let period, period != "本期" else { return true }
        if period.hasSuffix("30天") { return window?.usesPayday == false && window?.days == 30 }
        return window?.usesPayday != false
    }
}
