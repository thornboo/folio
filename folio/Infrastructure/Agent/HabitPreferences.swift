import Foundation

/// The ledger contains the original choices. This device file contains only
/// consent, opaque source tokens and a local operation counter for snoozes.
struct HabitPreferences: Codable, Equatable, Sendable {
    enum Change {
        case learning(Bool)
        case later(RuleSuggestion)
        case mute(RuleSuggestion)
        case resetDismissals
    }

    let binding: UUID
    private(set) var version: UUID
    private(set) var enabled = false
    private var muted = Set<String>()
    private var dismissed = [String: Int64]()

    var hasDismissals: Bool { !muted.isEmpty || !dismissed.isEmpty }

    private func subject(_ suggestion: RuleSuggestion) -> String {
        StatementValues.digest(["habit-source", binding.uuidString, suggestion.id])
    }

    func permits(_ suggestion: RuleSuggestion) -> Bool {
        guard enabled, binding == suggestion.scope.binding, version == suggestion.preferencesID else { return false }
        let key = subject(suggestion)
        return !muted.contains(key) && suggestion.newestChoice > dismissed[key, default: 0]
    }

    private static func url(in workspace: AgentWorkspace) -> URL {
        workspace.database.deletingLastPathComponent().appending(path: "ClassificationPreferences")
    }

    @MainActor
    static func read(in workspace: AgentWorkspace) throws -> Self {
        do {
            let saved = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(in: workspace)))
            if saved.binding == workspace.binding { return saved }
        } catch CocoaError.fileReadNoSuchFile {
            // First use has no consent. Reading must not create a profile.
        }
        return Self(binding: workspace.binding, version: workspace.binding)
    }

    @MainActor
    func applying(_ change: Change, in workspace: AgentWorkspace) throws -> Self {
        guard try Self.read(in: workspace) == self else { throw AgentFailure.stale }
        var next = self
        switch change {
        case .learning(let enabled):
            next.enabled = enabled
        case .later(let suggestion):
            guard permits(suggestion) else { throw AgentFailure.stale }
            next.dismissed[subject(suggestion)] = suggestion.recordedThrough
        case .mute(let suggestion):
            guard permits(suggestion) else { throw AgentFailure.stale }
            let key = subject(suggestion)
            next.muted.insert(key)
            next.dismissed[key] = nil
        case .resetDismissals:
            next.muted.removeAll()
            next.dismissed.removeAll()
        }
        next.version = UUID()
        try JSONEncoder().encode(next).write(to: Self.url(in: workspace), options: [.atomic, .completeFileProtection])
        return next
    }
}
