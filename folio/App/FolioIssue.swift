import Foundation

/// Opt in only when every description is app-authored. File providers and remote
/// services can include paths, account names or entire responses in their errors.
protocol FolioUserError: LocalizedError {}

enum FolioIssue {
    case ledger, file, archive, attachment, inbox, mailbox, question, model
    case backup(BackupError)

    func message(_ error: Error) -> String {
        if let known = error as? FolioUserError, let text = known.errorDescription, !text.isEmpty {
            return text
        }
        if error is SpendingPlan.Failure { return "金额超出可计算范围，请核对计划设置。" }
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return "设备存储空间不足。请先释放空间，再核对上次操作结果。"
        }
        switch self {
        case .ledger: return "暂时无法完成操作。请解锁设备并检查存储空间，重试前先核对账本。"
        case .file: return ImportError.access.localizedDescription
        case .archive: return "无法解锁账单。请核对解压密码，或重新选择原始压缩包。"
        case .attachment: return "附件无法读取，请核对原邮件或单独导入账单文件。"
        case .inbox: return "暂时无法读取共享副本。请刷新收件箱，或在 folio 中直接选择原件。"
        case .mailbox: return "无法读取邮件，请核对原件或单独导入账单文件。"
        case .question: return "这次没有算出可靠的结果，请核对查询范围或稍后再试。"
        case .model: return "暂时无法完成模型请求。可返回本机核对，重试前请检查服务用量。"
        case .backup(let failure): return failure.localizedDescription
        }
    }
}

extension LedgerError: FolioUserError {}
extension CreditError: FolioUserError {}
extension PlanningError: FolioUserError {}
extension SavingsError: FolioUserError {}
extension WishError: FolioUserError {}
extension BalanceCheckError: FolioUserError {}
extension BudgetError: FolioUserError {}
extension ExpenseError: FolioUserError {}
extension MerchantError: FolioUserError {}
extension BatchCorrectionError: FolioUserError {}
extension LedgerProjectError: FolioUserError {}
extension IncomePlanError: FolioUserError {}
extension FinancingError: FolioUserError {}
extension FundError: FolioUserError {}
extension ImportError: FolioUserError {}
extension LegacyMigrationError: FolioUserError {}
extension LegacyReader.Failure: FolioUserError {}
extension XLSXReader.Failure: FolioUserError {}
extension ReceiptImageProcessor.Failure: FolioUserError {}
extension ShareFailure: FolioUserError {}
extension MailSyncError: FolioUserError {}
extension MailboxError: FolioUserError {}
extension MailBillError: FolioUserError {}
extension BackupError: FolioUserError {}
extension BackupCipher.Failure: FolioUserError {}
