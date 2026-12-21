import Foundation

struct ReconciliationOrigin: Sendable {
    let file: Int
    let row: Int
}

struct ReconciliationTarget: Sendable {
    let source: StatementSource?
    let merchant: String
    let date: Date
    let projected: Bool
}

struct ReconciliationChoices: Equatable, Sendable {
    var period: ReconciliationPeriod?
    var accounts: [Int: [String: String]] = [:]
    var held = Set<Int>()
    var includeHistory = false
}

/// Row numbers start over in each export. Assign one local index per observation
/// and keep the original position for display. Never derive an order ID from it.
struct ReconciliationInput: Sendable {
    let documents: [StatementDocument]
    let choices: ReconciliationChoices
    let scope: RuleScope
    let origins: [Int: ReconciliationOrigin]
    let outside: Int
    let statements: [StatementDocument]

    init(documents: [StatementDocument], choices: ReconciliationChoices, scope: RuleScope) throws {
        guard !documents.isEmpty, documents.count <= ShareWriter.maximumCount else { throw ImportError.size }
        var count = 0
        var excluded = 0
        var lines = [StatementSource: [StatementLine]]()
        var skips = [StatementSource: [StatementDocument.Skipped]]()
        var positions = [Int: ReconciliationOrigin]()
        for (file, document) in documents.enumerated() {
            // Distinct platform accounts are never conflated by a bulk import.
            guard document.scope == FamiliarMerchants.defaultScope, !document.fromImage else {
                throw ImportError.invalidChoice
            }
            count += document.skipped.count + document.lines.count
            guard count <= 10_000 else { throw ImportError.size }
            skips[document.source, default: []] += document.skipped
            for var line in document.lines {
                try Task.checkCancellation()
                let key = positions.count + 1
                positions[key] = ReconciliationOrigin(file: file, row: line.row)
                guard choices.period?.contains(line.day) != false else {
                    excluded += 1
                    continue
                }
                line.row = key
                lines[document.source, default: []].append(line)
            }
        }
        guard count > 0 else { throw ImportError.empty }
        self.documents = documents
        self.choices = choices
        self.scope = scope
        self.origins = positions
        self.outside = excluded
        // All files for one provider see each other's conflicting IDs and
        // overlapping rows. Wallets precede the bank regardless of picker order.
        statements = StatementSource.allCases.compactMap { source in
            guard var selected = lines[source], !selected.isEmpty else { return nil }
            selected.sort {
                if $0.seconds != $1.seconds { return $0.seconds < $1.seconds }
                return $0.id == $1.id ? $0.row < $1.row : $0.id < $1.id
            }
            return StatementDocument(
                source: source, scope: FamiliarMerchants.defaultScope,
                lines: selected, skipped: skips[source] ?? [])
        }
    }

    func options(for document: StatementDocument) -> ImportOptions {
        var options = ImportOptions()
        options.includeHistory = choices.includeHistory
        for line in document.lines {
            if let file = origins[line.row]?.file, let account = choices.accounts[file]?[line.method] {
                options.rowAccounts[line.row] = account
            }
            if choices.held.contains(line.row) { options.deferred.insert(line.row) }
        }
        return options
    }
}

struct ReconciliationPlan: Identifiable, Sendable {
    let id = UUID()
    let input: ReconciliationInput
    let groups: [ImportPreview]
    let targets: [String: ReconciliationTarget]
    let postingIDs: [Int: UUID]
    let expires = ContinuousClock.now.advanced(by: .seconds(300))

    var origins: [Int: ReconciliationOrigin] { input.origins }
    var documents: [StatementDocument] { input.documents }
    var outside: Int { input.outside }
    var newCount: Int { groups.reduce(0) { $0 + $1.newCount } }
    var matches: Int { groups.reduce(0) { $0 + $1.matchedCount } }
    var pending: Int { groups.reduce(0) { $0 + $1.reviewCount } }
    var duplicates: Int { groups.reduce(0) { $0 + $1.duplicates } }
    /// The first duplicate of an identity already existed in the ledger. Later
    /// occurrences belong to the current selection, regardless of file order.
    var repeatedInSelection: Int {
        groups.reduce(0) { total, group in
            var seen = Set<String>()
            return total
                + group.items.count { item in
                    !seen.insert(item.line.id).inserted && item.decision == .duplicate
                }
        }
    }
    var importCount: Int { newCount + matches + pending }

    /// Filtered-out or malformed rows must remain available to reconcile later.
    func removableFiles(_ files: [ShareFile]) -> [ShareFile] {
        guard files.count == documents.count else { return [] }
        var keep = Set<String>()
        for (file, document) in zip(files, documents) {
            if document.lines.isEmpty || document.requiresManualReview
                || document.lines.contains(where: { input.choices.period?.contains($0.day) == false })
            {
                keep.insert(file.id)
            }
        }
        var removed = Set<String>()
        return files.filter { !keep.contains($0.id) && removed.insert($0.id).inserted }
    }
}
