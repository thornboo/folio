import Foundation
import Testing

@testable import folio

struct FolioIssueTests {
    private struct ProviderFailure: LocalizedError {
        var errorDescription: String? { "/private/test-account/bill.csv?merchant=private-merchant" }
    }

    @Test func onlyReviewedMessagesReachTheUser() throws {
        let unknown = ProviderFailure()
        let messages = [
            FolioIssue.file.message(unknown), FolioIssue.attachment.message(unknown),
            FolioIssue.archive.message(unknown), FolioIssue.question.message(unknown),
            messageForLedgerError(unknown), BackupError.unavailable.message(for: unknown),
            MailboxError.message(unknown), RemoteModelError.message(for: unknown),
        ]
        #expect(messages.allSatisfy { !$0.isEmpty && !$0.contains("private") && !$0.contains("test-account") })
        #expect(RemoteModelError.message(for: unknown) != RemoteModelError.message(for: RemoteModelError.changed))
        #expect(messageForLedgerError(ImportError.stale) == ImportError.stale.errorDescription)
        #expect(FolioIssue.inbox.message(ShareFailure.unavailable).contains("直接选择"))
        #expect(FolioIssue.file.message(CocoaError(.fileWriteOutOfSpace)).contains("空间不足"))

        do {
            _ = try DelimitedReader.rows(Data("时间,金额\n\"错误,1".utf8))
            Issue.record("An unterminated quoted cell must be rejected")
        } catch {
            #expect(FolioIssue.file.message(error).contains("引号"))
            #expect(messageForLedgerError(error) == FolioIssue.file.message(error))
        }
    }
}
