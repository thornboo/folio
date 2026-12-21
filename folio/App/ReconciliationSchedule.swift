import Foundation

/// A reminder covers the oldest outstanding closed period, not a rolling
/// number of days since an arbitrary file was last imported.
struct ReconciliationDue: Equatable, Sendable {
    let period: ReconciliationPeriod
    let sources: Set<StatementSource>

    var names: String {
        StatementSource.allCases.filter(sources.contains).map(\.name).joined(separator: "、")
    }
}

/// A reminder, an unresolved transaction and an unprocessed file are different
/// signals. None provides a reliable amount to subtract from the cash forecast.
struct ReconciliationStatus: Sendable {
    struct Channel: Identifiable, Sendable {
        let source: StatementSource
        let tracked: Bool
        let verifiedThrough: String?
        let outstanding: ReconciliationPeriod?
        let pending: Int
        var id: StatementSource { source }
    }

    let channels: [Channel]
    let incoming: Int
    var incomplete = false
    var pending: Int { channels.reduce(0) { $0 + $1.pending } }
    var estimated: Bool { incomplete || incoming > 0 || pending > 0 || channels.contains { $0.outstanding != nil } }

    var due: ReconciliationDue? {
        guard let period = channels.compactMap(\.outstanding).min(by: { $0.start < $1.start }) else { return nil }
        return ReconciliationDue(
            period: period, sources: Set(channels.filter { $0.outstanding == period }.map(\.source)))
    }
}

struct ReconciliationSchedule: Codable, Equatable, Sendable {
    private struct Check: Codable, Equatable, Sendable {
        let source: StatementSource
        let period: ReconciliationPeriod
        let batches: Set<String>
    }

    private(set) var cadence: ReconciliationCadence = .off
    private(set) var sources = Set(StatementSource.allCases)
    private var first = [StatementSource: ReconciliationPeriod]()
    private var checks = [Check]()
    // Optional for existing installations. Retain only the current reminder's
    // unconfirmed export ranges and their local evidence, never file metadata.
    private var exports: [Check]?

    mutating func configure(_ frequency: ReconciliationCadence, sources selected: Set<StatementSource>, today: String) {
        if cadence != frequency {
            checks.removeAll()
            first.removeAll()
            exports = nil
        }
        sources = selected
        exports?.removeAll { !selected.contains($0.source) }
        cadence = frequency
        for source in selected where first[source] == nil { first[source] = frequency.lastClosed(on: today) }
    }

    /// Remember split exports across sessions. A confirmed import is still
    /// distinct from the user confirming that a period is complete.
    mutating func record(
        _ plan: ReconciliationPlan, for due: ReconciliationDue, inbox: ImportInbox, today: String
    ) {
        guard self.due(on: today, inbox: inbox) == due,
            plan.input.choices.period == nil || plan.input.choices.period == due.period
        else { return }
        let active = Set(inbox.batches.filter { !$0.undone }.map(\.id))
        var existing = (exports ?? []).filter { $0.batches.isSubset(of: active) }
        let entries = inbox.linked.values.flatMap { $0 } + inbox.pending
        let byID = Dictionary(grouping: entries.filter { !$0.undone }, by: \.id)
        for document in plan.documents where due.sources.contains(document.source) && !document.requiresManualReview {
            guard let range = document.declaredPeriod else { continue }
            let start = max(due.period.start, range.start)
            let end = min(due.period.end, range.end)
            guard start <= end else { continue }
            let lines = document.lines.filter { (start...end).contains($0.day) }
            guard !lines.isEmpty, lines.allSatisfy({ byID[$0.id] != nil }) else { continue }
            let batches = Set(lines.flatMap { byID[$0.id] ?? [] }.map(\.batchID))
            guard !batches.isEmpty, batches.isSubset(of: active) else { continue }
            let item = Check(source: document.source, period: .init(start: start, end: end), batches: batches)
            if !existing.contains(item) { existing.append(item) }
        }
        exports = existing.isEmpty ? nil : Array(existing.suffix(128))
    }

    func coverage(
        for plan: ReconciliationPlan?, due: ReconciliationDue?, inbox: ImportInbox
    ) -> [ReconciliationCoverage] {
        let target = plan?.input.choices.period ?? due?.period
        let tracking = target == due?.period ? due?.sources ?? [] : []
        let documents = plan?.documents ?? []
        let active = Set(inbox.batches.filter { !$0.undone }.map(\.id))
        let pending = Set(inbox.pending.filter { target?.contains($0.line.day) != false }.map(\.source))
        return StatementSource.allCases.compactMap { source in
            let relevant = documents.contains { $0.source == source }
            guard tracking.contains(source) || relevant else { return nil }
            let prior = (exports ?? []).filter {
                tracking.contains(source) && $0.source == source && $0.batches.isSubset(of: active)
                    && target?.contains($0.period.start) == true && target?.contains($0.period.end) == true
            }
            let unresolved =
                pending.contains(source)
                || plan?.groups.contains { $0.document.source == source && $0.reviewCount > 0 } == true
            return ReconciliationCoverage(
                source: source, target: target, documents: documents, previous: prior.map(\.period), pending: unresolved
            )
        }
    }

    func due(on today: String, inbox: ImportInbox) -> ReconciliationDue? {
        status(on: today, inbox: inbox).due
    }

    /// Walk from the first scheduled period. A later confirmation cannot bridge
    /// an undone import, and the most recent payment is never a verification date.
    func status(on today: String, inbox: ImportInbox, incoming: Int = 0) -> ReconciliationStatus {
        let latest = cadence.lastClosed(on: today)
        let active = checks.isEmpty ? [] : Set(inbox.batches.filter { !$0.undone }.map(\.id))
        var channels = [ReconciliationStatus.Channel]()
        for source in StatementSource.allCases {
            let pending = inbox.pending.count { $0.source == source && !$0.undone }
            let tracked = latest != nil && sources.contains(source)
            guard tracked || pending > 0 else { continue }
            var verified: String?
            var outstanding: ReconciliationPeriod?
            if tracked, let latest {
                var next: ReconciliationPeriod? = first[source] ?? latest
                for check in checks where check.source == source && check.period == next {
                    guard check.period.end <= latest.end, check.batches.isSubset(of: active) else { break }
                    verified = check.period.end
                    next = cadence.nextDue(on: today, after: check.period)
                }
                if let next, next.end <= latest.end { outstanding = next }
            }
            channels.append(
                .init(
                    source: source, tracked: tracked, verifiedThrough: verified, outstanding: outstanding,
                    pending: pending))
        }
        return ReconciliationStatus(channels: channels, incoming: incoming)
    }

    /// Only an explicit acknowledgment advances the selected sources. Keep a
    /// link to the evidence so undoing a relevant import reopens that period.
    mutating func complete(
        _ due: ReconciliationDue, sources selected: Set<StatementSource>, inbox: ImportInbox, today: String
    ) throws {
        guard !selected.isEmpty, selected.isSubset(of: due.sources), self.due(on: today, inbox: inbox) == due
        else { throw ImportError.stale }
        let evidence = inbox.linked.values.flatMap { $0 } + inbox.pending
        for source in selected {
            let batches = Set(
                evidence.lazy.filter {
                    $0.source == source && !$0.undone && due.period.contains($0.line.day)
                }.map(\.batchID))
            checks.removeAll { $0.source == source && $0.period == due.period }
            checks.append(Check(source: source, period: due.period, batches: batches))
            exports?.removeAll { $0.source == source && due.period.contains($0.period.start) }
        }
        checks.sort { $0.period.start < $1.period.start }
    }

    private struct Local: Codable {
        let binding: UUID
        let schedule: ReconciliationSchedule
    }

    private static func file(in workspace: AgentWorkspace) -> URL {
        workspace.database.deletingLastPathComponent().appending(path: "ReconciliationSchedule")
    }

    static func load(in workspace: AgentWorkspace) -> Self {
        guard let data = try? Data(contentsOf: file(in: workspace)),
            let value = try? JSONDecoder().decode(Local.self, from: data), value.binding == workspace.binding
        else { return Self() }
        return value.schedule
    }

    func persist(in workspace: AgentWorkspace) throws {
        let data = try JSONEncoder().encode(Local(binding: workspace.binding, schedule: self))
        try data.write(to: Self.file(in: workspace), options: [.atomic, .completeFileProtection])
    }
}
