import Foundation
import Testing
import UIKit

@testable import folio

@MainActor
struct ReceiptVisionTests {
    /// A programmatically drawn receipt, independent of the user's photo library.
    static func sample(refund: Bool = false) -> Data {
        let lines =
            refund
            ? [
                "退款成功", "支付平台 微信支付", "商户 青禾书屋", "实际退款 ¥12.60", "原订单金额 ¥89.00",
                "退款去向 零钱", "退款时间 2026-01-17 10:23:40", "退款单号 202601170123456789",
            ]
            : [
                "支付成功", "支付平台 支付宝", "商户 蓝湾咖啡", "实付 ¥23.50", "商品原价 ¥26.50",
                "付款方式 工资卡", "付款时间 \(BusinessDay.local(Date())) 00:00:01", "交易号 202601160123456789",
            ]
        let size = CGSize(width: 900, height: 960)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            (refund ? UIColor.black : UIColor.white).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (n, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 48, y: 48 + n * 112),
                    withAttributes: [
                        .font: n == 3 ? UIFont.boldSystemFont(ofSize: 54) : UIFont.systemFont(ofSize: 42),
                        .foregroundColor: refund ? UIColor.white : UIColor.black,
                    ])
            }
        }
    }

    @Test(arguments: [false, true]) func realRendererAndVisionScanAReceiptWithoutSharingRawPixels(refund: Bool)
        async throws
    {
        let data = Self.sample(refund: refund)
        // Seed the opt-in system picker tests with these two generated fixtures.
        Attachment.record(data, named: refund ? "ReceiptRefund.png" : "ReceiptPayment.png")
        let image = try await ReceiptImageProcessor.prepare(data)
        #expect(image.fingerprint == StatementValues.hash(data))
        #expect(image.jpeg != data)
        #expect(ModelCodec.validReceiptJPEG(image.jpeg))
        #expect(image.inspected)
        #expect(image.redactions > 0)
        let proof = ReceiptEvidence(text: image.text)
        #expect(proof.localReading?.event == (refund ? .refund : .expense))
        #expect(proof.localReading?.amountFen == (refund ? 1260 : 2350))
        if !refund {
            let payment = try #require(proof.localReading)
            #expect(proof.verifiesExpense(payment))
        }
    }
}
