import Foundation

/// One atomic snapshot keeps a grant and its pending evidence inseparable.
/// The main-app intent and settings perform each read/modify/write on the main
/// actor without suspending. Nothing here can write to the financial ledger.
struct PaymentNoticeJournal: Codable, Equatable, Sendable {
    struct Item: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let origin: PaymentNoticeOrigin
        let notice: PaymentNotice
        // Absence also means an 8G.2B item can never inherit a later rule.
        var policy: UUID?
        var review: ImportReason?
    }

    let binding: UUID
    private(set) var grants: [PaymentNoticeOrigin: Date] = [:]
    private(set) var items: [Item] = []
    private(set) var overflow: Set<PaymentNoticeOrigin> = []

    var sources: Set<PaymentNoticeOrigin> { Set(grants.keys) }

    mutating func set(_ source: PaymentNoticeOrigin, enabled: Bool, now: Date) {
        if enabled {
            if grants[source] == nil { grants[source] = now }
        } else {
            grants[source] = nil
            items.removeAll { $0.origin == source }
            overflow.remove(source)
        }
    }

    func allows(_ source: PaymentNoticeOrigin, deliveredAt: Date, now: Date) -> Bool {
        guard let enabled = grants[source] else { return false }
        return deliveredAt >= enabled && deliveredAt <= now && now.timeIntervalSince(deliveredAt) <= 86400
    }

    @discardableResult
    mutating func append(_ notice: PaymentNotice, from source: PaymentNoticeOrigin, now: Date, policy: UUID? = nil)
        -> Bool
    {
        guard source.owns(notice), allows(source, deliveredAt: notice.receivedAt, now: now),
            !items.contains(where: { $0.origin == source && notice.repeats($0.notice) })
        else { return false }
        guard items.count < PaymentNoticePreview.maximumCount else {
            // Don't evict unreviewed items to make room for untrusted input.
            overflow.insert(source)
            return false
        }
        items.append(.init(id: UUID(), origin: source, notice: notice, policy: policy))
        return true
    }

    /// Never promote a declined payment when an allowance resets or a merchant
    /// later becomes familiar. A newly delivered item has a different local ID.
    mutating func finish(_ outcomes: [UUID: ImportReason]) {
        for i in items.indices {
            guard let reason = outcomes[items[i].id] else { continue }
            items[i].policy = nil
            items[i].review = reason
        }
    }

    mutating func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
    }

    mutating func acknowledgeOverflow() {
        overflow.removeAll()
    }

    private static let fileName = "PaymentNotices"

    static func file(in workspace: AgentWorkspace) -> URL {
        workspace.database.deletingLastPathComponent().appending(path: fileName)
    }

    @MainActor
    static func discard(in directory: URL) {
        let file = directory.appending(path: fileName)
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return }
        try? FileManager.default.removeItem(at: file)
    }

    @MainActor
    static func read(in workspace: AgentWorkspace, now: Date = .now) throws -> Self {
        var local = try snapshot(in: workspace)
        let count = local.items.count
        local.items.removeAll { now.timeIntervalSince($0.notice.receivedAt) > 30 * 86400 }
        if count != local.items.count { try local.persist(in: workspace) }
        return local
    }

    /// A database transaction may recheck a frozen request, but never edit the queue.
    static func snapshot(in workspace: AgentWorkspace) throws -> Self {
        let file = file(in: workspace)
        let empty = Self(binding: workspace.binding)
        do {
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true, let size = properties.fileSize, size <= 256 * 1024
            else { throw ImportError.stale }
            let local = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
            guard local.binding == workspace.binding else { return empty }
            guard local.items.count <= PaymentNoticePreview.maximumCount,
                Set(local.items.map(\.id)).count == local.items.count,
                local.overflow.isSubset(of: local.sources),
                local.items.allSatisfy({ item in
                    guard let grant = local.grants[item.origin] else { return false }
                    return item.origin.owns(item.notice) && item.notice.receivedAt >= grant
                })
            else { throw ImportError.stale }

            return local
        } catch CocoaError.fileReadNoSuchFile {
            return empty
        } catch CocoaError.fileNoSuchFile {
            return empty
        }
    }

    @MainActor
    func persist(in workspace: AgentWorkspace) throws {
        guard workspace.binding == binding else { throw ImportError.stale }
        var url = Self.file(in: workspace)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
