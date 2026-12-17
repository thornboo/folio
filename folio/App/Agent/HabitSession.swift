import Foundation
import Observation

/// One generation per visible ledger. A refresh that races a lock, restore,
/// opt-out, or dismissal cannot publish results into its successor.
@MainActor @Observable
final class HabitSession {
    private(set) var suggestions = [RuleSuggestion]()
    private(set) var unavailable = false
    private(set) var loading = false
    private var preferences: HabitPreferences?
    private var scope: RuleScope?
    private var generation = UUID()

    var enabled: Bool { preferences?.enabled == true }
    var hasDismissals: Bool { preferences?.hasDismissals == true }
    var ready: Bool { preferences != nil }

    func clear() {
        generation = UUID()
        preferences = nil
        scope = nil
        suggestions = []
        unavailable = false
        loading = false
    }

    func refresh(in ledger: LedgerSession) async {
        clear()
        let token = generation
        loading = true
        defer { if token == generation { loading = false } }
        do {
            let scope = try ledger.currentRuleScope()
            let workspace = try ledger.reviewWorkspace(for: scope.revision)
            let settings = try HabitPreferences.read(in: workspace)
            guard token == generation, !Task.isCancelled else { return }
            self.scope = scope
            preferences = settings
            guard settings.enabled else { return }
            let results = try await ledger.ruleSuggestions(scope: scope, preferences: settings)
            guard token == generation, !Task.isCancelled, try ledger.currentRuleScope() == scope,
                try HabitPreferences.read(in: workspace) == settings
            else { return }
            suggestions = results
        } catch {
            guard token == generation, !Task.isCancelled else { return }
            unavailable = true
        }
    }

    func change(_ change: HabitPreferences.Change, in ledger: LedgerSession) async throws {
        guard let scope, let preferences, try ledger.currentRuleScope() == scope else { throw AgentFailure.stale }
        switch change {
        case .later(let suggestion), .mute(let suggestion):
            guard suggestions.contains(suggestion) else { throw AgentFailure.stale }
        case .learning, .resetDismissals:
            break
        }
        let workspace = try ledger.reviewWorkspace(for: scope.revision)
        _ = try preferences.applying(change, in: workspace)
        await refresh(in: ledger)
    }

    func validate(_ suggestion: RuleSuggestion, in ledger: LedgerSession) throws {
        guard let scope, scope == suggestion.scope, suggestions.contains(suggestion),
            try ledger.currentRuleScope() == scope
        else { throw AgentFailure.stale }
        let workspace = try ledger.reviewWorkspace(for: scope.revision)
        guard try HabitPreferences.read(in: workspace).permits(suggestion) else { throw AgentFailure.stale }
    }
}
