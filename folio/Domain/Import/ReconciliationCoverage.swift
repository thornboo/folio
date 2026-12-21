import Foundation

/// Coverage describes exported days. Only an explicit confirmation advances the schedule.
struct ReconciliationCoverage: Identifiable, Sendable {
    let source: StatementSource
    let period: ReconciliationPeriod?
    let gaps: [ReconciliationPeriod]
    let hasFiles: Bool
    let unknownRange: Bool
    let needsReview: Bool
    var id: StatementSource { source }
    var canSuggest: Bool { hasFiles && period != nil && gaps.isEmpty && !unknownRange && !needsReview }

    init(
        source: StatementSource, target: ReconciliationPeriod?, documents: [StatementDocument],
        previous: [ReconciliationPeriod] = [], pending: Bool = false
    ) {
        self.source = source
        let selected = documents.filter { $0.source == source }
        let declared = selected.compactMap(\.declaredPeriod)
        let ranges = (declared + previous).sorted { $0.start < $1.start }
        hasFiles = !selected.isEmpty || !previous.isEmpty
        unknownRange = declared.count != selected.count
        needsReview = pending || selected.contains(where: \.requiresManualReview)
        if let target {
            period = target
        } else if let first = ranges.first, let last = ranges.map(\.end).max() {
            period = ReconciliationPeriod(start: first.start, end: last)
        } else {
            period = nil
        }
        gaps = period.map { Self.missing(in: $0, covered: ranges) } ?? []
    }

    // Sweep inclusive ranges once. Never infer missing days from the spacing of payments.
    private static func missing(in target: ReconciliationPeriod, covered: [ReconciliationPeriod])
        -> [ReconciliationPeriod]
    {
        var cursor = target.start
        var result = [ReconciliationPeriod]()
        for range in covered {
            if range.end < cursor { continue }
            if range.start > target.end { break }
            if range.start > cursor, let end = adjacent(to: range.start, offset: -1) {
                result.append(ReconciliationPeriod(start: cursor, end: end))
            }
            if range.end >= target.end { return result }
            guard let next = adjacent(to: range.end, offset: 1) else { return [target] }
            cursor = next
        }
        result.append(ReconciliationPeriod(start: cursor, end: target.end))
        return result
    }

    private static func adjacent(to day: String, offset: Int) -> String? {
        guard let date = CreditCycle.date(day, timeZone: .gmt) else { return nil }
        return BusinessDay.local(date.addingTimeInterval(Double(offset) * 86400), timeZone: .gmt)
    }
}
