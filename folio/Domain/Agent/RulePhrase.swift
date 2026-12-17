import Foundation

/// A local form shortcut. Only complete phrases naming one known source and
/// one existing category can fill a draft. No text grants permission to act.
struct RulePhrase: Sendable {
    let source: RuleSource
    let category: LedgerCategory
    let singleFen: Int64
    let monthlyFen: Int64?

    static func parse(_ text: String, sources: [RuleSource], categories: [LedgerCategory]) -> RulePhrase? {
        guard text.utf8.count <= 1024, !text.contains(where: \.isNewline) else { return nil }
        var phrase = text.trimmingCharacters(in: .whitespaces)
        if phrase.hasSuffix("。") { phrase.removeLast() }
        let terms = phrase.split(separator: "单笔", omittingEmptySubsequences: false)
        guard terms.count == 2 else { return nil }
        let target = terms[1].split(separator: "归到", omittingEmptySubsequences: false)
        guard target.count == 2 else { return nil }

        // Keep spaces and punctuation inside names. Different account IDs or
        // hashed statement scopes may have exactly the same visible labels.
        let subject = terms[0].trimmingCharacters(in: .whitespaces)
        let matches = sources.filter { source in
            let account = source.accountName
            let provider = source.provider.name
            let merchant = source.merchant
            return subject.utf8.elementsEqual("\(account) \(provider) \(merchant)".utf8)
                || subject.utf8.elementsEqual("以后用\(account)走\(provider)，在\(merchant)".utf8)
                || subject.utf8.elementsEqual("以后用\(account)走\(provider),在\(merchant)".utf8)
        }
        let path = target[1].trimmingCharacters(in: .whitespaces)
        let choices = categories.filter {
            path == $0.path || path == $0.path.replacingOccurrences(of: " / ", with: "里的")
                || path == $0.path.replacingOccurrences(of: " / ", with: "/")
        }
        guard matches.count == 1, let source = matches.first,
            choices.count == 1, let category = choices.first
        else { return nil }

        var limits = target[0].trimmingCharacters(in: .whitespaces)
        if limits.hasSuffix("就") { limits.removeLast() }
        let parts = limits.split(separator: "每月", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return nil }
        var first = parts[0].trimmingCharacters(in: .whitespaces)
        if parts.count == 2 && (first.hasSuffix("，") || first.hasSuffix(",")) { first.removeLast() }
        guard let single = amount(first) else { return nil }
        var monthly: Int64?
        if parts.count == 2 {
            guard let cap = amount(String(parts[1])), cap >= single else { return nil }
            monthly = cap
        }
        return RulePhrase(source: source, category: category, singleFen: single, monthlyFen: monthly)
    }

    private static func amount(_ part: String) -> Int64? {
        var value = part.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("不超过") { value.removeFirst(3) }
        guard value.hasSuffix("元") else { return nil }
        let digits = value.dropLast().trimmingCharacters(in: .whitespaces)
        guard !digits.hasPrefix("."), !digits.hasSuffix("."), let fen = Yuan.parse(digits), fen > 0 else { return nil }
        return fen
    }
}
