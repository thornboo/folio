import AppIntents
import Foundation
import UIKit

/// Navigation only. An intent never receives a ledger write ticket.
struct ShortcutRequest: Identifiable {
    enum Destination: Equatable {
        case entry(SpokenExpense?)
        case inbox
        case overview
    }

    let id = UUID()
    let expires = ContinuousClock.now.advanced(by: .seconds(90))
    let destination: Destination
}

enum ShortcutFailure: LocalizedError {
    case unavailable, busy, needsAccount, unclear, unreadable

    var errorDescription: String? {
        switch self {
        case .unavailable: "请解锁设备并在 folio 打开账本后重试。"
        case .busy: "请先完成 folio 中正在处理的操作。"
        case .needsAccount: "请先在 folio 添加一个扣款账户，再说一笔支出。"
        case .unclear: "请只说一笔人民币支出，例如“支付宝买咖啡 19.9 元”。"
        case .unreadable: "无法读取账单，请确认文件已下载后重试。"
        }
    }
}

extension LedgerSession {
    static let spokenFundsKey = "shortcutSpokenFundsBinding"

    private func shortcutSnapshot() async throws -> LedgerSnapshot {
        try Task.checkCancellation()
        guard acceptsShares, !appLock.isLocked, UIApplication.shared.isProtectedDataAvailable else {
            throw ShortcutFailure.unavailable
        }
        guard !saving else { throw ShortcutFailure.busy }
        if case .loading = state { await load() }
        if case .ready(let value) = state, value.plan.window.today != BusinessDay.local(.now) { await load() }
        try Task.checkCancellation()
        guard case .ready(let snapshot) = state, !saving, UIApplication.shared.isProtectedDataAvailable else {
            throw ShortcutFailure.unavailable
        }
        return snapshot
    }

    func openShortcut(_ destination: ShortcutRequest.Destination) async throws {
        let snapshot = try await shortcutSnapshot()
        if case .entry(.some) = destination, snapshot.isEmpty { throw ShortcutFailure.needsAccount }
        if let shortcut, .now < shortcut.expires { throw ShortcutFailure.busy }
        shortcut = ShortcutRequest(destination: destination)
    }

    func takeShortcut(_ id: UUID) -> ShortcutRequest.Destination? {
        guard let request = shortcut, request.id == id, !saving else { return nil }
        shortcut = nil
        guard .now < request.expires, case .ready = state, UIApplication.shared.isProtectedDataAvailable else {
            return nil
        }
        return request.destination
    }

    /// Never send ledger data to the next Shortcuts action. Only the optional
    /// Siri dialog gets the same discretionary projection that the home card uses.
    func shortcutFunds() async throws -> String? {
        let snapshot = try await shortcutSnapshot()
        guard !snapshot.accounts.isEmpty, let projection = snapshot.plan.projection,
            snapshot.plan.window.today == BusinessDay.local(.now),
            let workspace = try? reviewWorkspace(for: snapshot.revision),
            preferences.string(forKey: Self.spokenFundsKey) == workspace.binding.uuidString
        else { return nil }
        let period = snapshot.plan.window.usesPayday ? "发薪前" : "未来 30 天"
        let fen = projection.discretionaryFen
        if fen < 0 { return "\(period)预计还差 \(Yuan.input(fen).dropFirst()) 元。" }
        if reconciliationStatus(for: snapshot).estimated {
            return "\(period)预计可支配 \(Yuan.input(fen)) 元，请在 folio 核对账单。"
        }
        return "\(period)还能花 \(Yuan.input(fen)) 元。"
    }

    func receiveShortcut(_ files: [IntentFile]) async throws {
        guard !files.isEmpty else { throw ShareFailure.empty }
        guard files.count <= ShareWriter.maximumCount else { throw ShareFailure.size }
        let snapshot = try await shortcutSnapshot()
        let grant: UUID?
        if let workspace = try? reviewWorkspace(for: snapshot.revision) {
            grant = try? PostingPolicy.read(in: workspace).shortcutGrant
        } else {
            grant = nil
        }
        do {
            try await Self.enqueue(files, root: shareRoot, grant: grant)
        } catch let failure as ShareFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Provider errors may contain the user's filename or a private path.
            throw ShortcutFailure.unreadable
        }
        // A successful handoff stays successful even if an editor occupies the UI.
        guard !appLock.isLocked, case .ready(let current) = state, current.revision == snapshot.revision else { return }
        inbox.refresh()
        if shortcut == nil, case .ready = state { shortcut = ShortcutRequest(destination: .inbox) }
    }

    @concurrent
    private static func enqueue(_ files: [IntentFile], root: URL?, grant: UUID?) async throws {
        let writer = try ShareWriter(root: root, origin: .shortcut(grant))
        defer { writer.cancel() }
        for file in files {
            try Task.checkCancellation()
            if let url = file.fileURL {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try writer.append(file: url, suggestedName: file.filename, type: file.type)
            } else {
                try writer.append(data: file.data, suggestedName: file.filename, type: file.type)
            }
        }
        try Task.checkCancellation()
        try writer.publish()
    }
}
