import Foundation

struct LedgerProject: Identifiable, Equatable, Sendable {
    let id: String
    let name: String

    static func normalizedName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum LedgerProjectError: LocalizedError {
    case invalidName, duplicateName, unavailable, invalidExpense

    var errorDescription: String? {
        switch self {
        case .invalidName: "请填写项目名称。"
        case .duplicateName: "已有同名项目，请直接选择已有项目。"
        case .unavailable: "项目已不可用，请重新选择。"
        case .invalidExpense: "只能为未撤销的支出选择项目。"
        }
    }
}
