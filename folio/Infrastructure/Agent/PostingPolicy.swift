import Foundation

/// The only durable permission to post without showing a batch confirmation.
/// A restored ledger has a different device binding. Its audit history cannot
/// be decoded as a live grant.
struct PostingPolicy: Codable, Equatable, Sendable {
    let binding: UUID
    private(set) var version: UUID
    private(set) var changed: Int64 = 0
    private(set) var rules: [StandingRule] = []
    private(set) var shortcutGrant: UUID?

    func permits(_ origin: ShareFile.Origin) -> Bool {
        switch origin {
        case .shareSheet: true
        case .shortcut(let grant): grant != nil && grant == shortcutGrant
        }
    }

    private static func url(in workspace: AgentWorkspace) -> URL {
        workspace.database.deletingLastPathComponent().appending(path: "StandingPosting")
    }

    static func read(in workspace: AgentWorkspace) throws -> Self {
        do {
            let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(in: workspace)))
            if value.binding == workspace.binding {
                guard value.changed > 0, Set(value.rules.map(\.id)).count == value.rules.count,
                    value.rules.allSatisfy({
                        $0.draft.valid && !$0.accountName.isEmpty && $0.granted > 0
                            && $0.granted <= value.changed && $0.granted <= 253_402_300_799
                    })
                else { throw ImportError.stale }
                return value
            }
        } catch CocoaError.fileReadNoSuchFile {
            // First launch has no standing permissions.
        }
        return Self(binding: workspace.binding, version: workspace.binding)
    }

    @MainActor
    private func store(_ rules: [StandingRule], now: Int64, in workspace: AgentWorkspace, shortcuts: Bool? = nil) throws
    {
        guard try Self.read(in: workspace) == self else { throw ImportError.stale }
        var next = self
        if let shortcuts {
            // A new grant never adopts queued items from before consent or revocation.
            next.shortcutGrant = shortcuts ? UUID() : nil
        }
        next.version = UUID()
        next.changed = max(changed, now)
        next.rules = rules
        try JSONEncoder().encode(next).write(to: Self.url(in: workspace), options: [.atomic, .completeFileProtection])
    }

    @MainActor
    func setShortcutPosting(_ enabled: Bool, now: Int64, in workspace: AgentWorkspace) throws {
        guard !enabled || (now >= changed && now > 0 && now <= 253_402_300_799) else { throw ImportError.stale }
        try store(rules, now: enabled ? now : changed, in: workspace, shortcuts: enabled)
    }

    @MainActor
    func authorize(_ draft: PostingDraft, account: String, now: Int64, in workspace: AgentWorkspace) throws {
        guard draft.valid, now >= changed, now > 0, now <= 253_402_300_799,
            !rules.contains(where: { $0.id != draft.id && $0.active(at: now) && $0.draft.overlaps(draft) })
        else { throw ImportError.invalidChoice }
        let rule = StandingRule(
            draft: draft, accountName: account, generation: UUID(), granted: now, enabled: true)
        try store([rule] + rules.filter { $0.id != rule.id }, now: now, in: workspace)
    }

    @MainActor
    func pause(_ target: StandingRule?, now: Int64, in workspace: AgentWorkspace) throws {
        guard target.map(rules.contains) ?? true else { throw ImportError.stale }
        var next = rules
        for i in next.indices where target == nil || next[i] == target { next[i].enabled = false }
        try store(next, now: now, in: workspace)
    }
}
