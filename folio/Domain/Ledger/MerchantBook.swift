import Foundation

/// Only the source and complete original label are used for a confirmed match.
struct MerchantAlias: Hashable, Identifiable, Sendable {
    let source: StatementSource?
    let original: String

    var id: Self { self }
    var origin: String { source?.name ?? "流水备注" }
    var provider: String { "folio.merchant." + (source?.rawValue ?? "memo") }

    static func observed(_ entry: LedgerEntry, in imports: ImportInbox) -> Set<Self> {
        guard entry.kind == .expense, !entry.isReversed else { return [] }
        let links = (imports.linked[entry.id] ?? []).filter {
            $0.transactionID == entry.id && !$0.undone && $0.state == "accepted"
                && (!$0.createdEntry || $0.hasActiveEntry)
        }
        var result = Set(links.compactMap(Self.evidence))
        // A statement-created memo may just be an item description. It must
        // never become a second, less restrictive path to the same evidence.
        if !entry.createdFromStatement, !links.contains(where: \.createdEntry),
            let memo = cleaned(entry.memo), memo != entry.channel
        {
            result.insert(Self(source: nil, original: memo))
        }
        return result
    }

    static func evidence(_ event: ImportEvidence) -> Self? {
        guard !event.undone, event.line.identifiedMerchant, event.line.kind.ordinary == .expense,
            event.line.direction == .outgoing
        else { return nil }
        return Self(source: event.source, original: event.line.merchant)
    }

    private static let generic: Set<String> = [
        "支付宝", "支付宝支付", "微信", "微信支付", "财付通", "银联", "云闪付", "银联云闪付", "银行", "扫码支付",
        "商户", "消费", "支付", "转账", "收款码", "购物", "其他", "未知", "未知商户", "餐饮", "早餐", "午餐", "晚餐",
        "超市", "便利店", "咖啡", "外卖", "打车", "交通", "充值", "退款", "美团", "美团外卖", "饿了么", "京东支付",
    ]

    private static func unwrapped(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"^(?:微信支付|支付宝支付|支付宝|财付通|云闪付|银联支付|微信|银联|美团外卖|美团|饿了么|京东支付)\s*[-－:：*＊]\s*"#,
            with: "", options: .regularExpression)
    }

    static func usable(_ text: String) -> Bool {
        guard (2..<80).contains(text.count), !text.contains("\0"), StatementValues.display(text) == text else {
            return false
        }
        let base = unwrapped(text)
        return base.count >= 2 && !generic.contains(base) && base.contains(where: \.isLetter)
            && !base.contains(where: { "*＊•●…".contains($0) })
    }

    /// Branch and payment wrappers are hints for review, never match keys.
    var suggestedName: String? {
        let base = Self.unwrapped(original).replacingOccurrences(
            of: #"\s*(?:\([^()（）]{1,20}店\)|（[^()（）]{1,20}店）|[-－·][\p{L}\p{N}]{1,16}店)$"#,
            with: "", options: .regularExpression)
        guard Self.usable(base), base.filter(\.isLetter).count >= 2 else { return nil }
        return base
    }
}

struct MerchantBook: Sendable {
    struct Link: Identifiable, Equatable, Sendable {
        let alias: MerchantAlias
        let partyID: String
        let name: String
        var id: MerchantAlias { alias }
    }

    var links: [MerchantAlias: Link] = [:]

    func name(for event: ImportEvidence) -> String? {
        MerchantAlias.evidence(event).flatMap { links[$0]?.name }
    }

    func name(for entry: LedgerEntry, in imports: ImportInbox) -> String? {
        let names = Set(MerchantAlias.observed(entry, in: imports).compactMap { links[$0]?.name })
        return names.count == 1 ? names.first : nil
    }

    struct Suggestion: Identifiable, Sendable {
        let name: String
        let aliases: [MerchantAlias]
        var id: String { name }
    }

    /// Only the management screen needs to group every unconfirmed label.
    struct Review: Sendable {
        let available: [MerchantAlias]
        let suggestions: [Suggestion]
        let linked: [Link]
        let counts: [MerchantAlias: Int]

        init(_ snapshot: LedgerSnapshot) {
            let book = snapshot.merchants
            var counts: [MerchantAlias: Int] = [:]
            for entry in snapshot.entries {
                for alias in MerchantAlias.observed(entry, in: snapshot.imports) {
                    counts[alias, default: 0] += 1
                }
            }
            self.counts = counts
            linked = book.links.values.sorted {
                ($0.name, $0.alias.original, $0.alias.provider) < ($1.name, $1.alias.original, $1.alias.provider)
            }
            let options = counts.keys.filter { book.links[$0] == nil && MerchantAlias.usable($0.original) }.sorted {
                ($0.original, $0.provider) < ($1.original, $1.provider)
            }
            available = options
            let known = Set(linked.map(\.name))
            let groups = Dictionary(grouping: options, by: \.suggestedName)
            suggestions = groups.compactMap { name, aliases -> Suggestion? in
                guard let name, aliases.count > 1 || known.contains(name) else { return nil }
                return Suggestion(name: name, aliases: aliases)
            }.sorted { $0.name < $1.name }
        }
    }
}

enum MerchantError: LocalizedError {
    case invalidName, stale

    var errorDescription: String? {
        switch self {
        case .invalidName: "请填写完整、可辨认的商户名称，避免使用平台名、账号或遮罩字符。"
        case .stale: "商户或流水已变化，请返回后重新选择。"
        }
    }
}
