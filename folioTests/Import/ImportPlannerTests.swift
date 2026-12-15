import Foundation
import Testing

@testable import folio

struct ImportPlannerTests {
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
