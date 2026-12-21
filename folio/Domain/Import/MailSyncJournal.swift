import Foundation

/// Save only a reference to a message. Subjects, senders, bodies and attachments
/// are redownloaded for review and never become part of this device journal.
struct MailQueueItem: Codable, Equatable, Identifiable, Sendable {
    enum Reason: String, Codable, Sendable {
        case queued, review, summary, locked, incomplete, unreadable, tooLarge, changed, permission

        var title: String {
            switch self {
            case .queued: "等待解析"
            case .review: "核对账单明细"
            case .summary: "还款摘要 · 仅查看"
            case .locked: "附件需要密码"
            case .incomplete: "部分明细需要核对"
            case .unreadable: "无法识别，请核对原件"
            case .tooLarge: "超过 24 MB，请单独导入附件"
            case .changed: "邮件已变化，请重新查找"
            case .permission: "不在自动入账授权范围内"
            }
        }
    }

    let id: UUID
    let accountID: UUID
    let validity: UInt32
    let uid: UInt32
    let fingerprint: String
    let received: Int64
    let mailDate: Date?
    // Capture both grants at discovery. A later permission cannot adopt a backlog.
    let permission: UUID
    let policy: UUID?
    var reason: Reason
    var details: String?

    init(_ message: MailboxCandidate, received: Int64, permission: UUID, policy: UUID?) {
        id = UUID()
        accountID = message.accountID
        validity = message.validity
        uid = message.id
        fingerprint = Self.digest(message)
        self.received = received
        mailDate = message.date
        self.permission = permission
        self.policy = policy
        reason = message.readable ? .queued : .tooLarge
    }

    static func digest(_ message: MailboxCandidate) -> String {
        StatementValues.digest([
            message.subject, message.sender, String(message.size),
            message.date.map { String($0.timeIntervalSince1970) } ?? "",
        ])
    }
}

struct MailboxTrack: Codable, Equatable, Sendable {
    var enabled = false
    var sources = Set<StatementSource>()
    var permission = UUID()
    var granted: Int64 = 0
    var validity: UInt32?
    var cursor: UInt32 = 0
    var lastCheck: Date?
    var hasMore = false
    var issue: String?
    var pending = [MailQueueItem]()

    mutating func enqueue(_ page: MailboxPage, at now: Int64, policy: UUID?) throws {
        let reset = validity != nil && validity != page.validity
        if reset {
            // Old UIDs can now point at entirely different messages. Revoke
            // posting and make the freshly scanned range review-only.
            pending.removeAll()
            sources.removeAll()
            permission = UUID()
            issue = "邮箱编号已重置。已重新查找近 30 天的账单，请核对并重新授权自动入账。"
        } else {
            guard page.scannedThrough >= cursor else { throw MailboxError.stale }
            issue = nil
        }
        guard pending.count + page.messages.count <= 200 else { throw MailSyncError.full }
        pending += page.messages.map {
            MailQueueItem($0, received: now, permission: permission, policy: sources.isEmpty ? nil : policy)
        }
        validity = page.validity
        cursor = page.scannedThrough
        hasMore = page.hasMore
        lastCheck = Date(timeIntervalSince1970: TimeInterval(now))
    }
}

enum MailSyncError: LocalizedError {
    case full, sender, storage, stale

    var errorDescription: String? {
        switch self {
        case .full: "待处理邮件较多，请先核对或忽略部分邮件。进度已保留。"
        case .sender: "请先在邮箱设置中指定完整的发件人地址。"
        case .storage: "无法读写本机同步进度，已暂停同步。"
        case .stale: "同步设置已变化，请重新打开邮箱。"
        }
    }
}

/// The protected directory is excluded from backups. Replacing a ledger
/// rotates its binding, so neither a cursor nor consent can cross ledgers.
struct MailSyncJournal: Codable, Equatable, Sendable {
    let binding: UUID
    var tracks: [UUID: MailboxTrack] = [:]

    var enabled: Bool { tracks.values.contains(where: \.enabled) }

    private static func url(_ workspace: AgentWorkspace) -> URL {
        workspace.database.deletingLastPathComponent().appending(path: "MailSync-v1")
    }

    static func read(in workspace: AgentWorkspace) throws -> Self {
        do {
            let data = try Data(contentsOf: url(workspace))
            let current = try JSONDecoder().decode(Self.self, from: data)
            if current.binding == workspace.binding {
                for (account, track) in current.tracks {
                    guard track.granted > 0, track.enabled || track.sources.isEmpty, track.pending.count <= 200,
                        track.pending.allSatisfy({
                            $0.accountID == account && $0.validity == track.validity && $0.uid > 0
                                && $0.uid <= track.cursor
                        })
                    else { throw MailSyncError.storage }
                }
                return current
            }
        } catch CocoaError.fileReadNoSuchFile {
            // Never enable an account by inference.
        } catch { throw MailSyncError.storage }
        return Self(binding: workspace.binding)
    }

    @MainActor
    func write(in workspace: AgentWorkspace) throws {
        guard binding == workspace.binding else { throw MailSyncError.stale }
        do {
            try JSONEncoder().encode(self).write(to: Self.url(workspace), options: [.atomic, .completeFileProtection])
        } catch { throw MailSyncError.storage }
    }
}
