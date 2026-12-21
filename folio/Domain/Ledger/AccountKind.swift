/// Stable codes shared with accounts.kind. Display names belong to the UI.
enum AccountKind: String, CaseIterable, Sendable, Codable {
    case cash, bank, wallet
    case cashFund = "cash_fund"
    case storedValue = "stored_value"
    case receivable
    case creditCard = "credit_card"
    case payLater = "pay_later"
    case personalPayable = "personal_payable"
    case consumerLoan = "consumer_loan"
    case income, expense, equity, suspense

    enum Role: Sendable {
        case asset, liability, income, expense, equity, suspense
    }

    var role: Role {
        switch self {
        case .cash, .bank, .wallet, .cashFund, .storedValue, .receivable: .asset
        case .creditCard, .payLater, .personalPayable, .consumerLoan: .liability
        case .income: .income
        case .expense: .expense
        case .equity: .equity
        case .suspense: .suspense
        }
    }

    /// Eligibility only. Each account must also be explicitly selected.
    var canIncludeInCash: Bool {
        switch self {
        case .cash, .bank, .wallet, .cashFund: true
        default: false
        }
    }
}
