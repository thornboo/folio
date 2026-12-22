import SwiftUI

enum StatementMode {
    case standard
    case trial
}

/// Only row counts can be selected here. Keep amounts, identifiers and free text in the detailed preview.
struct TrialSummary: View {
    private let counts: String

    init(_ plan: ReconciliationPlan) {
        self.init(
            added: plan.newCount, matched: plan.matches, pending: plan.pending, duplicates: plan.duplicates,
            skipped: plan.documents.reduce(0) { $0 + $1.skipped.count }, outside: plan.outside)
    }

    init(_ totals: LegacyTotals, outside: Int) {
        // In the legacy planner a range filter is implemented as a skip on each excluded row.
        self.init(
            added: totals.added, matched: totals.matched, pending: totals.pending, duplicates: totals.duplicates,
            skipped: totals.skipped - outside, outside: outside)
    }

    private init(added: Int, matched: Int, pending: Int, duplicates: Int, skipped: Int, outside: Int) {
        counts = "试读预计新增 \(added) · 关联 \(matched) · 待确认 \(pending) · 重复 \(duplicates) · 跳过 \(skipped) · 范围外 \(outside)"
    }

    var body: some View {
        Text(counts)
            .font(.footnote)
            .textSelection(.enabled)
            .accessibilityIdentifier("trial.summary")
    }
}
