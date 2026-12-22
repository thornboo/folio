import Foundation
import Observation

/// Only these topic codes are eligible for a separately authorized ranking request.
enum FinancialSignal: String, CaseIterable, Sendable, Encodable, Hashable {
    case cashGap, payerGap, reserveGap, livingGap, spendingRise, repeatedSmall, wishGap
    case outlookGap, repaymentPressure, budgetPace, budgetAdjustment
}

/// This report lives in memory for one visible ledger. Individual sections can be
/// unavailable, e.g. a credit-only ledger can still compare recorded expenses.
struct FinancialAnalysis: Sendable {
    struct Key: Equatable, Sendable {
        let revision: UUID
        let day: String
        let limitFen: Int64
    }

    struct Purchase: Sendable {
        let wish: Wish
        let impact: WishImpact?
    }

    let id = UUID()
    let key: Key
    let forecast: CashForecast?
    let payerGaps: [FundingGap]
    let spending: SmallSpendingAnalysis?
    let purchase: Purchase?
    var outlook: CashOutlook? = nil
    /// Budget amounts, scopes, supporting details and renewal data stay local.
    var budgetReview: BudgetReview? = nil
    var renewalsDue = 0

    /// Local ordering always protects current obligations first. Deficits overlap:
    /// a bill that cannot be paid is also short of reserves and living expenses.
    var signals: [FinancialSignal] {
        var result: [FinancialSignal] = []
        if let forecast, forecast.cashGapFen > 0 { result.append(.cashGap) }
        if !payerGaps.isEmpty { result.append(.payerGap) }
        if let forecast, forecast.cashGapFen == 0 {
            if forecast.discretionaryFen < 0 {
                result.append(.reserveGap)
            } else if forecast.budgetGapFen > 0 {
                result.append(.livingGap)
            }
        }
        if spending?.isRising == true { result.append(.spendingRise) }
        if let impact = purchase?.impact, impact.additionalGapFen > 0 || impact.additionalCashGapFen > 0 {
            result.append(.wishGap)
        }
        if spending?.frequentGroup != nil { result.append(.repeatedSmall) }
        return result
    }

    /// A later cash shortage can matter even when the current window is fully funded.
    /// Keep the current-period headline independent of projected income and longer horizons.
    var outlookSignals: [FinancialSignal] {
        guard let outlook else { return [] }
        var result: [FinancialSignal] = []
        if let forecast, let first = outlook.firstCashGapDay ?? outlook.firstBudgetGapDay,
            first >= forecast.window.endExclusive
        {
            result.append(.outlookGap)
        }
        if outlook.pressureHigh && outlook.repaymentsFen > 0 { result.append(.repaymentPressure) }
        return result
    }

    /// Only the presence of a warning or a proposal can be opted into ranking.
    /// A model cannot supply prices, choose a budget or authorize changes.
    var budgetSignals: [FinancialSignal] {
        guard let budgetReview else { return [] }
        var result: [FinancialSignal] = []
        if !budgetReview.alerts.isEmpty { result.append(.budgetPace) }
        if !budgetReview.adjustments.isEmpty { result.append(.budgetAdjustment) }
        return result
    }

    var rankingSignals: [FinancialSignal] { signals + outlookSignals + budgetSignals }

    /// The payer and small-purchase rows already have their own space on
    /// Home. Present dated risks before an optional purchase or spending trend.
    var homeSignal: FinancialSignal? {
        let current = signals.first { $0 != .payerGap && $0 != .repeatedSmall }
        if current == .cashGap || current == .reserveGap || current == .livingGap { return current }
        return outlookSignals.first ?? current
    }

    /// Outlook and budget topics require a separate selection for this request.
    /// Refreshing a preview never opts back into a topic that was turned off.
    func previewSelection(retaining previous: Set<FinancialSignal>?) -> Set<FinancialSignal> {
        previous?.intersection(rankingSignals) ?? Set(signals)
    }
}

extension AgentCoordinator {
    /// Unlike import review, these read-only calls also work on a manual ledger.
    /// The local model receives no financial values and cannot change an amount or a date.
    static func analyze(
        _ snapshot: LedgerSnapshot, limitFen: Int64 = Int64(SmallSpending.defaultLimit),
        using model: any AgentModel = SimulatedAgentModel()
    ) async throws -> FinancialAnalysis {
        let plan = snapshot.plan
        let key = FinancialAnalysis.Key(revision: snapshot.revision, day: plan.window.today, limitFen: limitFen)
        var forecast: CashForecast?
        var outlook: CashOutlook?
        var spending: SmallSpendingAnalysis?
        var purchase: FinancialAnalysis.Purchase?
        try await round([AgentCall(.forecast), AgentCall(.compareSpending), AgentCall(.wishImpact)], using: model) {
            call in
            switch call.tool {
            case .forecast:
                forecast = try? CashForecast(plan: plan)
                outlook = try? CashOutlook(snapshot: snapshot)
                return .forecasted
            case .compareSpending:
                spending = try? SmallSpendingAnalysis(entries: snapshot.entries, today: key.day, limitFen: limitFen)
                return .compared
            case .wishImpact:
                // Compare one active wish in the user's priority order. Never treat
                // the whole wishlist as a scheduled payment or include paused wishes.
                if let wish = snapshot.wishes.lazy.filter({
                    ($0.status == .watching || $0.status == .saving) && $0.purchaseID == nil
                }).min(by: Wish.ordered) {
                    purchase = FinancialAnalysis.Purchase(wish: wish, impact: try? WishImpact(wish: wish, in: snapshot))
                }
                return .simulated
            default: throw AgentFailure.invalidRequest
            }
        }
        return FinancialAnalysis(
            key: key, forecast: forecast, payerGaps: plan.gaps, spending: spending, purchase: purchase,
            outlook: outlook, budgetReview: try? BudgetReview(snapshot: snapshot, outlook: outlook),
            renewalsDue: snapshot.subscriptionDueCount)
    }
}

@MainActor @Observable
final class FinancialAnalysisSession {
    private(set) var report: FinancialAnalysis?
    private(set) var unavailable = false
    @ObservationIgnored private var request: (key: FinancialAnalysis.Key, token: UUID)?

    func clear() {
        request = nil
        report = nil
        unavailable = false
    }

    func refresh(
        _ key: FinancialAnalysis.Key, in ledger: LedgerSession, using model: any AgentModel = SimulatedAgentModel()
    ) async {
        guard !Task.isCancelled, key == ledger.analysisKey, case .ready(let snapshot) = ledger.state,
            report?.key != key
        else { return }
        // Two scenes may request the same snapshot. Let either finish without cancelling
        // its sibling, but never replace an already displayed report or revive a cleared one.
        if request?.key != key {
            request = (key, UUID())
            report = nil
        }
        unavailable = false
        let token = request?.token
        do {
            let result = try await AgentCoordinator.analyze(snapshot, limitFen: key.limitFen, using: model)
            guard !Task.isCancelled, request?.token == token, report == nil, result.key == ledger.analysisKey
            else { return }
            unavailable = false
            report = result
        } catch {
            guard !Task.isCancelled, request?.token == token, report == nil, key == ledger.analysisKey else { return }
            unavailable = true
        }
    }
}

extension LedgerSession {
    var analysisKey: FinancialAnalysis.Key? {
        guard case .ready(let snapshot) = state, !saving, !snapshot.isEmpty,
            !preferences.bool(forKey: "maskAmounts")
        else { return nil }
        let limit = preferences.object(forKey: "smallExpenseLimitFen") as? Int ?? SmallSpending.defaultLimit
        return .init(revision: snapshot.revision, day: snapshot.plan.window.today, limitFen: Int64(limit))
    }

    var currentAnalysis: FinancialAnalysis? {
        guard let report = finances.report, report.key == analysisKey else { return nil }
        return report
    }
}
