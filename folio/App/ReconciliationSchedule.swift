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

    mutating func configure(_ frequency: ReconciliationCadence, sources selected: Set<StatementSource>, today: String) {
        if cadence != frequency {
            checks.removeAll()
            first.removeAll()
        }
        sources = selected
        cadence = frequency
        for source in selected where first[source] == nil { first[source] = frequency.lastClosed(on: today) }
    }

    func due(on today: String, inbox: ImportInbox) -> ReconciliationDue? {
        guard let latest = cadence.lastClosed(on: today) else { return nil }
        let active = Set(inbox.batches.filter { !$0.undone }.map(\.id))
        var periods = [StatementSource: ReconciliationPeriod]()
        for source in sources {
            var next: ReconciliationPeriod? = first[source] ?? latest
            for check in checks where check.source == source && check.period == next {
                guard check.batches.isSubset(of: active) else { break }
                next = cadence.nextDue(on: today, after: check.period)
            }
            if let next, next.end <= latest.end { periods[source] = next }
        }
        guard let period = periods.values.min(by: { $0.start < $1.start }) else { return nil }
        return ReconciliationDue(period: period, sources: Set(periods.filter { $0.value == period }.keys))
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
