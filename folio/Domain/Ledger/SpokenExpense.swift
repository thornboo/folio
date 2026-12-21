import Foundation

/// A single CNY expense for the editor. A payment channel never selects a funding account.
struct SpokenExpense: Equatable, Sendable {
    let amountFen: Int64
    let memo: String
    let channel: String

    init?(_ text: String) {
        guard text.utf8.count <= 512, !text.contains(where: \.isNewline) else { return nil }
        var line = text.folding(options: .widthInsensitive, locale: nil)
        guard !line.contains(/收入|收款|到账|收到|工资|转账|转给|转入|转出|还款|退款|退回|返现|借款|提现|充值|存钱|余额|预算|流水|尾号/),
            !line.contains(/(?i)[+−\-负$€£%?]|美元|美金|港币|日元|欧元|USD|EUR|HKD|JPY/),
            !line.contains(/昨天|昨日|前天|明天|下周|上周|上个月/)
        else { return nil }

        line = line.replacing(/^\s*(?:请)?(?:帮我)?(?:记一笔|记下|记录)?\s*/, with: "")
        let method = /(?:通过|用)?(支付宝|微信支付|微信|云闪付|银行卡|现金)/
        if let match = line.firstMatch(of: method) {
            channel =
                switch match.1 {
                case "微信": "微信支付"
                case "银行卡": "银行"
                default: String(match.1)
                }
            line.replaceSubrange(match.range, with: " ")
            guard !line.contains(method) else { return nil }
        } else {
            channel = ""
        }

        let price =
            #/
            (?:人民币|¥)? \s*
            (?<yuan> [0-9]+(?:\.[0-9]+)? | [零一二两三四五六七八九十百]+(?=\s*[元块]) )
            (?: \s*(?:元|块钱|块)
                (?: \s*(?<jiao>[0-9零一二两三四五六七八九])[角毛] )?
                (?: \s*(?<fen>[0-9一二两三四五六七八九])分 )?
            )?
            /#
        guard let amount = line.firstMatch(of: price), let yuan = Self.parseYuan(amount.yuan),
            !amount.yuan.contains(".") || (amount.jiao == nil && amount.fen == nil),
            line[amount.range.upperBound...].prefixMatch(of: /^\s*(?:角|毛|分|折|号|个|点|半|左右|多|刀|斤|年|月|日)/) == nil
        else { return nil }
        let jiao = amount.jiao?.first?.wholeNumberValue ?? 0
        let fen = amount.fen?.first?.wholeNumberValue ?? 0
        let (total, overflow) = yuan.addingReportingOverflow(Int64(10 * jiao + fen))
        guard !overflow, total > 0 else { return nil }
        amountFen = total

        line.replaceSubrange(amount.range, with: " ")
        // Never combine fragments such as “5 00” or take one amount out of a longer bill.
        guard !line.contains(where: \.isNumber), !line.contains(/[.¥元块]/) else { return nil }
        memo = line.replacing(/(?:(?:支付|花费|付|消费|支出)了?|花了)(?=\s|$)/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacing(/^买了?\s*/, with: "")
    }

    private static func parseYuan(_ input: Substring) -> Int64? {
        if input.first?.isASCII == true { return Yuan.parse(String(input)) }
        // Accept canonical amounts through 九百九十九, rejecting ambiguous 一百五.
        let number = input.replacingOccurrences(of: "两", with: "二")
        let canonical =
            #/
            零 | [一二三四五六七八九] | [二三四五六七八九]?十[一二三四五六七八九]?
            | [一二三四五六七八九]百(?:零[一二三四五六七八九]|[一二三四五六七八九]十[一二三四五六七八九]?)?
            /#
        guard number.wholeMatch(of: canonical) != nil else { return nil }
        var units = 0
        var digit = 0
        for character in number {
            guard let value = character.wholeNumberValue else { return nil }
            if value >= 10 {
                units += max(1, digit) * value
                digit = 0
            } else {
                digit = value
            }
        }
        return Int64(units + digit) * 100
    }
}
