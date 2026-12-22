import Foundation
import Testing

@testable import folio

struct ImportPlannerTests {
    @Test func recoveryMatchesBankEvidenceWithoutSettlingAnotherIncome() throws {
        let wallet = try plan("2025-01-02 09:00:00,项目组,收入,100,工资卡,成功,W01").document
        let line = try #require(wallet.lines.first)
        var entry = LedgerEntry(
            id: "received", draft: .init(kind: .income, amountFen: line.amountFen, accountID: account.id),
            accountName: account.name, destinationName: nil, occurredAt: line.date, businessDay: line.day,
            reversedAt: nil, statementID: nil, linkedBill: nil, originalExpenseID: nil, refundedFen: 0,
            historical: false)
        entry.recoveryID = "recovery"
        let proof = ImportEvidence(
            batchID: "wallet", source: wallet.source, scope: wallet.scope, line: line, accountID: account.id,
            reason: nil, conflictsWith: nil, acceptedVersionFen: nil, linkID: "link", transactionID: entry.id,
            createdEntry: true, hasActiveEntry: true, state: "accepted", undone: false)
        let bank = try plan(
            """
            2025-01-02 09:00:30,支付宝-项目组,收入,100,工资卡,成功,B01
            2025-01-05 23:59:00,项目组,收入,100,工资卡,成功,B02
            2025-01-06 09:00:00,工资代发,收入,100,工资卡,成功,B03
            """, source: .bank
        ).document
        var planner = ImportPlanner(document: bank, accounts: [account], entries: [entry], bills: [], evidence: [proof])
        planner.funds = [
            .init(
                id: "pending", accountID: account.id, kind: .income, merchant: "项目组", amountFen: line.amountFen,
                startedAt: line.date, businessDay: line.day, expectedOn: nil, expenseID: nil, billID: nil,
                billName: nil, provider: .bank, orderHash: bank.lines.first?.externalID, events: [])
        ]
        let preview = try planner.preview(options: .init())
        #expect(preview.items.map(\.decision) == [.match(entry.id), .review(.candidate), .post])
        #expect(preview.settlementCount == 0 && preview.incomeFen == line.amountFen && !entry.canLinkIncome)
    }

    @Test func delayedBankCreditNearReceivedIncomeNeedsReview() throws {
        let text = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号
            2025-01-01 08:00:00,工资代发,收入,100,工资卡,成功,IN1
            2025-01-07 23:59:00,工资代发,收入,100,工资卡,成功,IN2
            2025-01-08 00:01:00,工资代发,收入,100,工资卡,成功,IN3
            """
        let document = try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: .bank)
        let income = LedgerEntry(
            id: "paid", draft: .init(kind: .income, amountFen: 10000, accountID: account.id),
            accountName: account.name, destinationName: nil, occurredAt: try #require(CreditCycle.date("2025-01-04")),
            businessDay: "2025-01-04", reversedAt: nil, statementID: nil, linkedBill: nil,
            originalExpenseID: nil, refundedFen: 0, historical: false,
            linkedIncome: .init(id: "salary", name: "工资", dueOn: "2024-12-31"))
        let planner = ImportPlanner(document: document, accounts: [account], entries: [income], bills: [], evidence: [])
        let preview = try planner.preview(options: .init())
        #expect(preview.items.map(\.decision) == [.review(.candidate), .review(.candidate), .post])
        #expect(preview.incomeFen == 10000)
        let eligible = document.lines.map { line in
            ImportEvidence(
                batchID: "bank", source: .bank, scope: document.scope, line: line, accountID: account.id,
                reason: .candidate, conflictsWith: nil, acceptedVersionFen: nil, linkID: nil, transactionID: nil,
                createdEntry: false, hasActiveEntry: false, state: "pending", undone: false
            ).canMatch(income, supportedBy: [])
        }
        #expect(eligible == [true, true, false])
        var tracked = planner
        tracked.funds = [
            .init(
                id: "tracked", accountID: account.id, kind: .income, merchant: "工资代发", amountFen: 10000,
                startedAt: income.occurredAt, businessDay: income.businessDay, expectedOn: nil, expenseID: nil,
                billID: nil, billName: nil, provider: .bank, orderHash: document.lines[1].externalID, events: [])
        ]
        let candidate = try tracked.preview(options: .init()).items[1]
        #expect(candidate.decision == .review(.candidate) && candidate.settlement == nil)
    }

    @Test func financingRequiresManualReviewOfTheExactCashMovement() throws {
        let text = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号,交易类型
            2025-01-01 09:00:00,银行,收入,1000,工资卡,成功,L01,贷款放款
            2025-01-01 09:10:00,张三,收入,100,工资卡,成功,L02,个人借入
            2025-01-01 09:20:00,张三,支出,200,工资卡,成功,L03,个人借出
            2025-01-01 09:30:00,张三,收入,200,工资卡,成功,L04,本金收回
            2025-01-01 09:40:00,银行,支出,103,工资卡,成功,L05,贷款还款
            2025-01-01 09:40:00,银行,支出,103,工资卡,成功,L06,扣款
            2025-01-01 09:40:00,银行,支出,103,工资卡,成功,L07,信用卡还款
            2025-01-01 09:50:00,张三,支出,8,工资卡,成功,L08,购物
            2025-01-01 09:40:00,工资代发,收入,103,工资卡,成功,L09,工资薪金
            """
        let document = try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: .bank)
        try #require(document.lines.count == 9)
        let line = document.lines[4]
        let payment = LedgerEntry(
            id: "paid", draft: .init(kind: .repayment, amountFen: 10300, accountID: account.id),
            accountName: account.name, destinationName: nil, occurredAt: line.date, businessDay: line.day,
            reversedAt: nil, statementID: nil, linkedBill: nil, originalExpenseID: nil, refundedFen: 0,
            historical: false,
            financing: .init(planID: "debt", kind: .consumer, principalFen: 10000, interestFen: 250, feeFen: 50))
        let result = try ImportPlanner(
            document: document, accounts: [account], entries: [payment], bills: [], evidence: []
        )
        .preview(options: .init())
        #expect(
            result.items.map(\.decision) == [
                .review(.loanDraw), .review(.loanDraw), .review(.loanOut), .review(.loanCollection),
                .review(.loanRepayment), .review(.candidate), .review(.repayment), .post, .post,
            ])
        #expect(result.expenseFen == 800 && result.incomeFen == 10300 && result.matchedCount == 0)
        func evidence(_ accountID: String?) -> ImportEvidence {
            ImportEvidence(
                batchID: "file", source: .bank, scope: document.scope, line: line, accountID: accountID,
                reason: line.reason, conflictsWith: nil, acceptedVersionFen: nil, linkID: nil, transactionID: nil,
                createdEntry: false, hasActiveEntry: false, state: "pending", undone: false)
        }
        let row = evidence(account.id)
        #expect(!row.canRecord && row.canMatch(payment, supportedBy: []))
        #expect(!evidence(nil).canMatch(payment, supportedBy: []))
        #expect(!evidence("other").canMatch(payment, supportedBy: []))
    }

    @Test func neverAutoPostsNeutralDirectionsMaskedMethodsOrSecondaryRepaymentColumns() throws {
        let text = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号,交易分类,交易类型
            2025-01-01 09:00:00,付款,/,−20,工资卡,成功,A01,其他,
            2025-01-01 09:00:00,银行,支出,500,工资卡,成功,A02,其他,信用卡还款
            2025-01-01 09:00:00,店铺,转出,70,工资卡,成功,A03,其他,
            2025-01-01 09:00:00,店铺,支出,20,卡 6222000011112222,成功,A04,其他,
            """
        let document = try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: .bank)
        let result = try ImportPlanner(document: document, accounts: [account], entries: [], bills: [], evidence: [])
            .preview(options: .init(accounts: ["卡 ••••": account.id]))
        #expect(
            result.items.map(\.decision) == [
                .review(.unclearFlow), .review(.repayment), .review(.transfer), .review(.missingAccount),
            ])
    }

    let account = ImportAccount(id: "bank", name: "工资卡", kind: .bank, openingDay: "2024-01-01", availableCredit: nil)
    let huabei = ImportAccount(
        id: "credit", name: "花呗", kind: .payLater, openingDay: "2024-01-01", availableCredit: 2000)

    func plan(_ rows: String, options: ImportOptions = .init(), source: StatementSource = .alipay) throws
        -> ImportPreview
    {
        let header = "交易时间,商户,收支,金额,支付方式,交易状态,流水号"
        let document = try StatementReader.decode(
            Data((header + "\n" + rows).utf8), format: "csv", preferredSource: source)
        return try ImportPlanner(document: document, accounts: [account, huabei], entries: [], bills: [], evidence: [])
            .preview(options: options)
    }

    @Test func samePriceAndTimeAreNotAnIdentity() throws {
        let preview = try plan(
            """
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,0001
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,0002
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,0001
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,
            """)
        #expect(preview.items.map(\.decision) == [.post, .post, .duplicate, .review(.missingID), .review(.missingID)])
        #expect(preview.newCount == 2 && preview.duplicates == 1 && preview.reviewCount == 2)
        #expect(preview.expenseFen == 3360 && preview.incomeFen == 0)
    }

    @Test func allVariantsOfConflictingNumbersWaitBeforePosting() throws {
        let preview = try plan(
            """
            2025-01-02 09:00:00,咖啡,支出,16.80,工资卡,成功,0001
            2025-01-02 09:00:00,咖啡,支出,18.80,工资卡,成功,0001
            2025-01-02 09:00:00,咖啡,收入,16.80,工资卡,成功,0001
            """)
        #expect(preview.newCount == 0 && preview.reviewCount == 3)
        #expect(preview.items.allSatisfy { $0.decision == .review(.conflict) })
        #expect(preview.items.last?.conflictsWith == preview.items.first?.line.id)
    }

    @Test func checksOpeningDayAndCumulativeCreditLimitAndAllowsDeferral() throws {
        let preview = try plan(
            """
            2023-01-02 09:00:00,咖啡,支出,16.80,工资卡,成功,0001
            2025-01-02 09:00:00,咖啡,支出,16.80,花呗,成功,0002
            2025-01-02 09:00:00,咖啡,支出,16.80,花呗,成功,0003
            2025-01-02 09:00:00,咖啡,支出,16.80,其他,成功,0004
            2025-01-02 09:00:00,咖啡,支出,16.80,工资卡,成功,0005
            2025-01-02 09:00:00,工资代发,收入,100,工资卡,成功,0006
            2025-01-02 09:00:00,咖啡,支出,16.80,工资卡,成功,0007
            """, options: .init(deferred: [6], excluded: [8]))
        #expect(
            preview.items.map(\.decision) == [
                .review(.beforeOpening), .post, .review(.overLimit), .review(.missingAccount), .review(.manual), .post,
                .excluded,
            ])
        #expect(preview.newCount == 2 && preview.expenseFen == 1680 && preview.incomeFen == 10000)
    }
}
