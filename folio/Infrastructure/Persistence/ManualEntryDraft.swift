import Foundation

/// One unfinished manual entry per ledger, outside its transferable SQLite image.
/// The original request ID survives a relaunch, including the commit-to-cleanup gap.
struct ManualEntryDraft: Codable, Equatable, Sendable {
    let binding: UUID
    let request: UUID
    let kind: String
    let expression: String
    let accountID: String
    let destinationID: String
    let category: String
    let channel: String
    let memo: String
    let date: Date
    let bill: PlannedBill?

    func canResume(in snapshot: LedgerSnapshot) -> Bool {
        guard let bill else { return true }
        return snapshot.plan.bills.contains(bill)
    }

    private static let fileName = "ManualEntryDraft"
    private static let limit = 64 * 1024

    @MainActor
    static func discard(in directory: URL) {
        let url = directory.appending(path: fileName)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return }
        try? FileManager.default.removeItem(at: url)
    }

    @MainActor
    private static func read(in workspace: AgentWorkspace) throws -> Self? {
        let url = workspace.database.deletingLastPathComponent().appending(path: fileName)
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= limit else { return nil }
            let draft = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            guard draft.binding == workspace.binding, ["expense", "income", "transfer"].contains(draft.kind),
                draft.expression.allSatisfy({ "0123456789.+-".contains($0) }),
                draft.date >= .distantPast, draft.date <= .distantFuture
            else { return nil }
            return draft
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        } catch is DecodingError {
            return nil
        }
    }

    @MainActor
    static func pending(in workspace: AgentWorkspace, snapshot: LedgerSnapshot) -> Self? {
        guard let draft = try? read(in: workspace) else { return nil }
        guard !snapshot.entries.contains(where: { $0.id == draft.request.uuidString }) else {
            discard(in: workspace.database.deletingLastPathComponent())
            return nil
        }
        return draft
    }

    @MainActor
    func remove(in workspace: AgentWorkspace) {
        guard binding == workspace.binding, let saved = try? Self.read(in: workspace), saved.request == request
        else { return }
        Self.discard(in: workspace.database.deletingLastPathComponent())
    }

    @MainActor @discardableResult
    func persist(in workspace: AgentWorkspace) throws -> Bool {
        guard binding == workspace.binding, try workspace.isCurrent() else { throw ImportError.stale }
        // A second sheet must not overwrite or cancel another request.
        if let saved = try Self.read(in: workspace), saved.request != request { return false }
        guard !expression.isEmpty || !category.isEmpty || !memo.isEmpty else {
            remove(in: workspace)
            return true
        }
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.limit else {
            remove(in: workspace)
            return false
        }
        let url = workspace.database.deletingLastPathComponent().appending(path: Self.fileName)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return true
    }
}
