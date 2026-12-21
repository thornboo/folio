import Foundation

/// Ephemeral review. Only parsed transaction documents can cross into reconciliation.
/// In particular, a statement balance is neither a purchase nor a repayment.
struct MailBill: Sendable {
    struct Summary: Equatable, Sendable {
        let totalFen: Int64
        let minimumFen: Int64?
        let dueDay: String?
    }

    struct Part: Sendable {
        let origin: String
        var documents: [StatementDocument] = []
        var summary: Summary?
        var notice: String?
        // Keep protected attachments only for this preview. Never retain their passwords.
        var lockedPDF: Data?
        var lockedZIP: Data?
        var isLocked: Bool { lockedPDF != nil || lockedZIP != nil }
        // Only structured file exports can use a file posting rule.
        var statementFile = false
    }

    let parts: [Part]
    private let manuallyUnlocked: Bool
    var documents: [StatementDocument] { parts.flatMap(\.documents) }
    var hasDetails: Bool { documents.contains { !$0.lines.isEmpty } }
    var needsAttention: Bool { parts.contains { $0.notice != nil || $0.isLocked } }

    var canPostFiles: Bool {
        !manuallyUnlocked && hasDetails && !needsAttention
            && parts.allSatisfy { $0.documents.isEmpty || $0.statementFile }
            && documents.allSatisfy { !$0.lines.isEmpty && !$0.requiresManualReview }
    }

    init(parts: [Part], manuallyUnlocked: Bool = false) throws {
        guard !parts.isEmpty else { throw MailBillError.noBill }
        self.parts = parts
        self.manuallyUnlocked = manuallyUnlocked
        let files = documents
        guard files.count <= ShareWriter.maximumCount,
            files.reduce(0, { $0 + $1.lines.count + $1.skipped.count }) <= 10_000
        else { throw MailBillError.limit }
    }
}

enum MailBillError: LocalizedError {
    case limit, noBill, fileType, password, archivePassword, pdf, archive

    var errorDescription: String? {
        switch self {
        case .limit: "请分开导入。单封邮件最多 24 MB，附件每份最多 16 MB，展开后合计最多 64 MB、24 份、10,000 行。"
        case .noBill: "没有识别到账单明细或还款摘要。请核对原邮件，或导入单独的账单文件。"
        case .fileType: "请选择原始邮件文件（.eml）。"
        case .password: "无法解锁 PDF，请核对这份附件的打开密码。"
        case .archivePassword: "无法解锁 ZIP，请核对这份附件的解压密码后重试。"
        case .pdf: "无法读取 PDF 文字。请核对原件，或将账单截图交给图片记账。"
        case .archive: "无法读取压缩包。请在本机解压后单独导入账单文件。"
        }
    }
}
