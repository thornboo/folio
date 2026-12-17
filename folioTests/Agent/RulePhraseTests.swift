import Testing

@testable import folio

struct RulePhraseTests {
    private let cafe = RuleSource(
        accountID: "card", accountName: "工资卡", provider: .alipay, scope: "work", merchant: "云朵咖啡")
    private let shop = RuleSource(
        accountID: "card", accountName: "工资卡", provider: .wechat, scope: "home", merchant: "云朵小铺")
    private let dining = LedgerCategory(id: "dining", path: "餐饮")
    private let coffee = LedgerCategory(id: "drink", path: "餐饮 / 咖啡")
    private let example = "工资卡 微信支付 云朵小铺 单笔30元 每月100元 归到餐饮"

    @Test func fullPhraseUsesAnExistingCategoryAndLeavesAnOmittedLimitUnset() throws {
        let text = "以后用工资卡走支付宝，在云朵咖啡单笔不超过 30 元就归到餐饮里的咖啡。"
        let result = try #require(
            RulePhrase.parse(
                text, sources: [cafe, shop],
                categories: [dining, coffee, LedgerCategory(id: "other", path: "购物 / 咖啡")]))
        #expect(result.source.scope == "work" && result.category == coffee)
        #expect(result.singleFen == 3000 && result.monthlyFen == nil)
    }

    @Test func shortFormPreservesExactFenAndCategoryPaths() throws {
        let sources = [shop, cafe]
        let categories = [dining, coffee]
        let result = try #require(RulePhrase.parse(example, sources: sources, categories: categories))
        #expect(result.source.scope == "home" && result.category == dining)
        #expect(result.singleFen == 3000 && result.monthlyFen == 10000)
        let second = try #require(
            RulePhrase.parse(
                "工资卡 支付宝 云朵咖啡 单笔0.01元 每月0.01元 归到餐饮 / 咖啡",
                sources: sources, categories: categories))
        #expect(second.singleFen == 1 && second.monthlyFen == 1 && second.category == coffee)
    }

    @Test func punctuationSeparatesLimitsWithoutFoldingMerchantWhitespace() throws {
        let source = RuleSource(
            accountID: "card", accountName: "工资卡", provider: .unionPay, scope: "home", merchant: "云朵 A")
        let text = "以后用工资卡走云闪付，在云朵 A 单笔不超过30元，每月不超过120.50元就归到餐饮"
        let draft = try #require(RulePhrase.parse(text, sources: [source], categories: [dining]))
        #expect(draft.singleFen == 3000 && draft.monthlyFen == 12050)
        let changed = "工资卡 云闪付 云朵A 单笔30元 每月120.50元 归到餐饮"
        #expect(RulePhrase.parse(changed, sources: [source], categories: [dining]) == nil)
    }

    @Test func duplicateScopesAccountsAndCategoryPathsCannotBeGuessed() {
        for alternate in [
            RuleSource(accountID: "card", accountName: "工资卡", provider: .wechat, scope: "work", merchant: "云朵小铺"),
            RuleSource(accountID: "other", accountName: "工资卡", provider: .wechat, scope: "home", merchant: "云朵小铺"),
        ] {
            #expect(RulePhrase.parse(example, sources: [shop, alternate], categories: [dining]) == nil)
        }
        let duplicate = LedgerCategory(id: "another", path: dining.path)
        #expect(RulePhrase.parse(example, sources: [shop], categories: [dining, duplicate]) == nil)
        #expect(RulePhrase.parse(example, sources: [cafe], categories: [dining]) == nil)
    }

    @Test func noPartialMatchesNegationsOrAdditionalInstructions() {
        for text in [
            "工资卡 微信支付 云朵 单笔30元 归到餐饮", "工资卡 支付宝 云朵小铺 单笔30元 归到餐饮",
            "工资卡 微信支付 云朵小铺 单笔30元 归到咖啡", "工资卡 微信支付 云朵小铺 单笔30元 不要归到餐饮",
            "不要" + example, example + "，立即启用", example + "\n" + example, example + "或购物",
            "工资卡 微信支付 云朵小铺 单笔超过30元 归到餐饮", "工资卡 微信支付 云朵小铺 单笔30元 单笔40元 归到餐饮",
        ] {
            #expect(RulePhrase.parse(text, sources: [shop, cafe], categories: [coffee, dining]) == nil)
        }
    }

    @Test func invalidOrConflictingCapsCannotTurnIntoMissingLimits() {
        for limits in [
            "0元", "-30元", "30.001元", "30.元", "30", "3 0元", "30元 每月", "30元 每月10元",
            "30元 每月-1元", "30元 每月0元", "30元，每月", "30元 每月100元 每月200元", "92233720368547759元",
        ] {
            let text = "工资卡 微信支付 云朵小铺 单笔\(limits) 归到餐饮"
            #expect(RulePhrase.parse(text, sources: [shop], categories: [dining]) == nil)
        }
    }
}
