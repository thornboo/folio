import Foundation
import Observation

/// A single file is a statement. Images from the same share can be reviewed
/// together. Keep the original slots stable when earlier images are removed.
struct SharedBatch: Identifiable, Sendable {
    let files: [ShareFile]
    var id: String { files.map(\.id).joined(separator: "|") }
    var photos: Bool { files.first?.kind == .image }
    var title: String {
        if photos { return "账单截图 · \(files.count) 张" }
        return (files.first?.kind.rawValue.uppercased() ?? "") + " 账单"
    }

    static func group(_ files: [ShareFile]) -> [Self] {
        var batches = [[ShareFile]]()
        var slots = [Int: Int]()
        var share: UUID?
        for file in files {
            if file.batch != share {
                share = file.batch
                slots.removeAll()
            }
            let slot = file.index / ReceiptPreview.maximumCount
            if file.kind == .image, let index = slots[slot] {
                batches[index].append(file)
            } else {
                if file.kind == .image { slots[slot] = batches.count }
                batches.append([file])
            }
        }
        return batches.map(Self.init)
    }
}

struct InboxSummary: Sendable {
    let source: String?
    let proposed: Int
    let pending: Int
    let linked: Int
    let duplicates: Int
    let unread: Int
    var overlap = 0

    var detail: String {
        let counts = [(proposed, "可入账"), (pending, "待核对"), (linked, "可关联"), (duplicates, "重复"), (unread, "未识别")]
        var parts = counts.filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }
        if overlap > 0 { parts.append("其中 \(overlap) 笔也在截图中") }
        return parts.joined(separator: " · ")
    }

    var duplicatesOnly: Bool {
        duplicates > 0 && proposed + pending + linked + unread == 0
    }
}

/// The queue is durable. Previews are transient and never grant authority
/// to contact a service or change balances.
@MainActor @Observable
final class ShareInbox {
    private(set) var batches = [SharedBatch]()
    private(set) var summaries = [String: InboxSummary]()
    private(set) var errors = [String: String]()
    private(set) var issue: String?
    private(set) var refreshID = UUID()
    private(set) var scanning = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var images = [String: ReceiptImage]()
    @ObservationIgnored private var folder: ShareFolder?

    var count: Int { batches.reduce(0) { $0 + $1.files.count } }

    func refresh() { refreshID = UUID() }

    func clear() {
        generation = UUID()
        batches = []
        summaries = [:]
        errors = [:]
        images = [:]
        folder = nil
        issue = nil
        scanning = false
    }

    @concurrent
    private static func scan(at root: URL?) async throws -> (ShareFolder, [SharedBatch]) {
        let folder = try ShareFolder(root: root)
        try? folder.discardAbandonedWrites()
        return (folder, SharedBatch.group(try folder.files()))
    }

    func load(in ledger: LedgerSession, snapshot: LedgerSnapshot) async {
        guard !Task.isCancelled, ledger.acceptsShares else { return }
        let token = UUID()
        generation = token
        scanning = true
        defer { if generation == token { scanning = false } }
        do {
            let (location, shares) = try await Self.scan(at: ledger.shareRoot)
            guard !Task.isCancelled, token == generation else { return }
            folder = location
            batches = shares
            issue = nil
            summaries = [:]
            errors = [:]
            let current = Set(shares.flatMap { $0.files.map(\.digest) })
            images = images.filter { current.contains($0.key) }
            guard !snapshot.isEmpty else { return }
            // Surface overlap even when neither source has been imported yet.
            // Only collect image event digests. File history stays in the ledger.
            var imageEvents = Set<String>()
            for batch in shares.filter(\.photos) + shares.filter({ !$0.photos }) {
                guard !Task.isCancelled, token == generation else { return }
                do {
                    let summary = try await summarize(batch, in: ledger, imageEvents: &imageEvents)
                    guard !Task.isCancelled, token == generation else { return }
                    summaries[batch.id] = summary
                } catch {
                    guard !Task.isCancelled, token == generation else { return }
                    errors[batch.id] = Self.message(error)
                }
            }
        } catch {
            guard !Task.isCancelled, token == generation else { return }
            issue = Self.message(error)
        }
    }

    static func message(_ error: Error) -> String {
        if let failure = error as? ShareFailure { return failure.localizedDescription }
        if let failure = error as? ImportError { return failure.localizedDescription }
        if let failure = error as? ReceiptImageProcessor.Failure { return failure.localizedDescription }
        return "暂时无法读取，请刷新后重试。"
    }

    private func summarize(_ batch: SharedBatch, in ledger: LedgerSession, imageEvents: inout Set<String>) async throws
        -> InboxSummary
    {
        if batch.photos {
            let prepared = try await pictures(batch)
            // Use the same local-only path as manual photo intake, without
            // either a remote request or a posting grant.
            let local = ReceiptSession()
            try local.prepare(prepared, in: ledger, remote: false)
            guard let id = local.request?.id else { throw ImportError.stale }
            try await local.recognize(id, in: ledger)
            let plan = local.plan
            for item in plan?.items ?? [] where item.decision != .duplicate && item.line.externalID != nil {
                imageEvents.insert(item.line.id)
            }
            return InboxSummary(
                source: nil, proposed: plan?.newCount ?? 0, pending: plan?.pendingCount ?? 0,
                linked: plan?.matches ?? 0, duplicates: plan?.duplicates ?? 0,
                unread: batch.files.count - prepared.count + local.failures.count)
        }
        let document = try await statement(batch, source: nil, alias: "")
        let preview = try await ledger.previewImport(document, options: .init())
        let overlap = preview.items.count { $0.decision != .duplicate && imageEvents.contains($0.line.id) }
        return InboxSummary(
            source: document.source.name, proposed: preview.newCount, pending: preview.reviewCount,
            linked: preview.matchedCount, duplicates: preview.duplicates, unread: preview.skipped, overlap: overlap)
    }

    @concurrent
    private static func decode(
        _ file: ShareFile, folder: ShareFolder, source: StatementSource?, alias: String
    ) async throws -> StatementDocument {
        try Task.checkCancellation()
        return try StatementReader.decode(
            folder.data(for: file), format: file.kind.rawValue, preferredSource: source, alias: alias)
    }

    func statement(_ batch: SharedBatch, source: StatementSource?, alias: String) async throws -> StatementDocument {
        guard let folder, let file = batch.files.first, !batch.photos else { throw ShareFailure.changed }
        return try await Self.decode(file, folder: folder, source: source, alias: alias)
    }

    @concurrent
    private static func picture(_ file: ShareFile, in folder: ShareFolder) async throws -> ReceiptImage {
        try Task.checkCancellation()
        return try await ReceiptImageProcessor.prepare(folder.data(for: file))
    }

    func pictures(_ batch: SharedBatch) async throws -> [ReceiptImage] {
        guard let folder, batch.photos else { throw ShareFailure.changed }
        let token = generation
        var result = [ReceiptImage]()
        var failure: Error = ShareFailure.empty
        for file in batch.files {
            try Task.checkCancellation()
            guard token == generation else { throw ImportError.stale }
            if let cached = images[file.digest] {
                result.append(cached)
                continue
            }
            do {
                let image = try await Self.picture(file, in: folder)
                try Task.checkCancellation()
                guard token == generation else { throw ImportError.stale }
                // Bound the preview cache to one full share, not the entire queue.
                if images.count >= ShareWriter.maximumCount, let evicted = images.keys.first {
                    images.removeValue(forKey: evicted)
                }
                images[file.digest] = image
                result.append(image)
            } catch {
                try Task.checkCancellation()
                guard token == generation else { throw ImportError.stale }
                failure = error
            }
        }
        guard !result.isEmpty else { throw failure }
        return result
    }

    @concurrent
    private static func delete(_ files: [ShareFile], from folder: ShareFolder) async throws {
        try folder.remove(files)
    }

    /// Called only after ledger commit, or after explicit removal. Never
    /// delete a failed, unselected, or manually skipped screenshot.
    func remove(_ files: [ShareFile]) async {
        guard let folder, !files.isEmpty else { return }
        do {
            try await Self.delete(files, from: folder)
            for file in files { images.removeValue(forKey: file.digest) }
            refresh()
        } catch {
            issue = "未能移除共享副本。已入账的交易不会受影响，请稍后刷新并重试。"
        }
    }
}
