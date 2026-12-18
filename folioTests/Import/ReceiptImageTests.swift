import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import folio

struct ReceiptImageTests {
    private typealias Processor = ReceiptImageProcessor

    @Test func malformedOversizeOrAnimatedInputNeverReachesVision() throws {
        let animated = try fixture(animated: true)
        for data in [
            Data(), Data("not a photo".utf8), animated, Data(count: Processor.maximumInputBytes + 1),
        ] {
            #expect(throws: Processor.Failure.self) {
                try Processor.process(data) { _ in
                    Issue.record("Invalid input reached a scanner")
                    return .init(fragments: [], codes: [])
                }
            }
        }
    }

    @Test func cancellationWinsBeforeDecoding() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await Processor.prepare(Data())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func rotatedImageIsDownsampledAndOriginalMetadataDoesNotSurvive() throws {
        let original = try fixture(width: 3200, height: 1600, orientation: 6)
        let before = try properties(original)
        #expect(before[kCGImagePropertyGPSDictionary] != nil)
        let prepared = try Processor.process(original) { image in
            #expect(image.height > image.width)
            #expect(image.height <= 1920)
            return .init(
                fragments: [("测试", CGRect(x: 0.2, y: 0.8, width: 0.25, height: 0.05))], codes: [])
        }
        #expect(prepared.inspected)
        #expect(prepared.fingerprint == StatementValues.hash(original))
        #expect(prepared.jpeg.count <= Processor.maximumJPEGBytes)
        #expect(prepared.jpeg.starts(with: [0xff, 0xd8]))
        #expect(prepared.jpeg.range(of: Data("private metadata".utf8)) == nil)
        let after = try properties(prepared.jpeg)
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect((after[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    }

    @Test func labelsAndValuesAreReadLocallyButHiddenAlongWithBarcodesInTheUploadedPixels() throws {
        let processed = try sample()
        #expect(processed.text == ["交易单号 ABC123", "实付 28.30"])
        #expect(processed.redactions == 3)
        #expect(try shade(processed, x: 0.2, y: 0.2) < 20)
        #expect(try shade(processed, x: 0.49, y: 0.2) < 20)
        #expect(try shade(processed, x: 0.7, y: 0.2) < 20)
        #expect(try shade(processed, x: 0.2, y: 0.5) > 235)
        #expect(try shade(processed, x: 0.7, y: 0.5) > 235)
        #expect(try shade(processed, x: 0.8, y: 0.85) < 20)
    }

    @Test func aSplitLabelHidesTheWholeValueRowButPreservesTheFollowingAmount() throws {
        let image = try Processor.process(fixture()) { _ in
            .init(
                fragments: [
                    ("姓", CGRect(x: 0.1, y: 0.85, width: 0.05, height: 0.06)),
                    ("名：", CGRect(x: 0.16, y: 0.85, width: 0.08, height: 0.06)),
                    ("张三", CGRect(x: 0.12, y: 0.7, width: 0.15, height: 0.06)),
                    ("实付 ￥28.30", CGRect(x: 0.1, y: 0.55, width: 0.6, height: 0.06)),
                ], codes: [])
        }
        #expect(image.text == ["姓 名：", "张三", "实付 ￥28.30"])
        #expect(try shade(image, x: 0.9, y: 0.12) < 20)
        #expect(try shade(image, x: 0.2, y: 0.27) < 20)
        #expect(try shade(image, x: 0.9, y: 0.27) < 20)
        #expect(try shade(image, x: 0.5, y: 0.42) > 235)
    }

    @Test func wrappedAddressIsCoveredUntilTheNextReceiptField() throws {
        let image = try Processor.process(fixture()) { _ in
            .init(
                fragments: [
                    ("收货地址：", CGRect(x: 0.1, y: 0.85, width: 0.3, height: 0.06)),
                    ("示例市示例区", CGRect(x: 0.1, y: 0.72, width: 0.4, height: 0.06)),
                    ("样本路六号", CGRect(x: 0.1, y: 0.59, width: 0.4, height: 0.06)),
                    ("订单号：", CGRect(x: 0.1, y: 0.46, width: 0.3, height: 0.06)),
                    ("￥28.30", CGRect(x: 0.6, y: 0.22, width: 0.3, height: 0.06)),
                ], codes: [])
        }
        #expect(try shade(image, x: 0.3, y: 0.25) < 20)
        #expect(try shade(image, x: 0.3, y: 0.38) < 20)
        #expect(try shade(image, x: 0.8, y: 0.51) < 20)
        // Vision missed a possible value line below the order label.
        #expect(try shade(image, x: 0.8, y: 0.63) < 20)
        #expect(try shade(image, x: 0.75, y: 0.75) > 235)
    }

    @Test func aMissingValueDoesNotHideTheNextPaymentField() throws {
        let image = try Processor.process(fixture()) { _ in
            .init(
                fragments: [
                    ("联系电话", CGRect(x: 0.1, y: 0.72, width: 0.3, height: 0.06)),
                    ("实际支付金额", CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.07)),
                    ("28.30", CGRect(x: 0.7, y: 0.6, width: 0.2, height: 0.07)),
                ], codes: [])
        }
        #expect(try shade(image, x: 0.9, y: 0.25) < 20)
        #expect(try shade(image, x: 0.8, y: 0.335) > 235)
        #expect(try shade(image, x: 0.8, y: 0.365) > 235)
    }

    @Test func aManualMaskIsClippedInTopLeftCoordinatesAndCannotReuseOldProof() throws {
        let original = try sample()
        let masked = try Processor.covering(
            original, normalized: CGRect(x: -0.2, y: 0, width: 0.3, height: 0.15))
        #expect(masked.id != original.id)
        #expect(masked.fingerprint == original.fingerprint)
        #expect(masked.text.isEmpty && masked.inspected)
        #expect(masked.redactions == original.redactions + 1)
        #expect(try shade(masked, x: 0.04, y: 0.07) < 20)
        #expect(try shade(masked, x: 0.04, y: 0.93) > 235)
        #expect(try shade(masked, x: 0.7, y: 0.2) < 20)
        #expect(try shade(original, x: 0.04, y: 0.07) > 235)
        #expect(throws: Processor.Failure.self) {
            try Processor.covering(original, normalized: CGRect(x: 2, y: 3, width: 1, height: 1))
        }
        #expect(throws: Processor.Failure.self) { try Processor.covering(original, normalized: .zero) }
    }

    @Test func absentOrFailedRecognitionIsNotReportedAsInspected() throws {
        let data = try fixture()
        let failed = try Processor.process(data) { _ in throw Processor.Failure.invalid }
        let blank = try Processor.process(data) { _ in .init(fragments: [], codes: []) }
        #expect(!failed.inspected && !blank.inspected)
        let covered = try Processor.covering(
            failed, normalized: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(!covered.inspected)
    }

    @Test func aWeakReadingCannotAuthorizePaymentButStillMasksIdentifyingDetails() throws {
        let data = try fixture()
        let image = try Processor.process(data) { _ in
            .init(
                fragments: [("A2B3C4D5E6", CGRect(x: 0.15, y: 0.7, width: 0.4, height: 0.2))],
                codes: [], reliable: false)
        }
        #expect(image.inspected && image.text.isEmpty)
        #expect(try shade(image, x: 0.35, y: 0.2) < 20)
        #expect(throws: CancellationError.self) {
            try Processor.process(data) { _ in throw CancellationError() }
        }
    }

    @Test func contactAndIdentifierMaskingDoesNotEraseOrdinaryMoneyOrTimes() {
        for text in [
            "电子邮箱 user@example.com", "手机号 138 1234 1234", "6222-0000 1111 2222", "订单号 A532", "凭证 １２３４５６",
        ] {
            #expect(Processor.sensitive(text))
        }
        for text in [
            "实付 ￥28.30", "2025年12月8日 10:13:00", "付款时间 2026-08-16 09:42", "招商银行(1234)", "优惠 -¥8.50",
        ] {
            #expect(!Processor.sensitive(text))
        }
    }

    private func sample() throws -> ReceiptImage {
        try Processor.process(fixture()) { _ in
            .init(
                fragments: [
                    ("ABC123", CGRect(x: 0.6, y: 0.74, width: 0.25, height: 0.1)),
                    ("实付", CGRect(x: 0.1, y: 0.45, width: 0.25, height: 0.1)),
                    ("28.30", CGRect(x: 0.6, y: 0.45, width: 0.25, height: 0.1)),
                    ("交易单号", CGRect(x: 0.1, y: 0.75, width: 0.25, height: 0.1)),
                ], codes: [CGRect(x: 0.7, y: 0.05, width: 0.2, height: 0.2)])
        }
    }

    private func fixture(
        width: Int = 480, height: Int = 400, orientation: Int = 1, animated: Bool = false
    ) throws
        -> Data
    {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let type: UTType = animated ? .gif : .jpeg
        let count = animated ? 2 : 1
        let encoder = try #require(
            CGImageDestinationCreateWithData(data, type.identifier as CFString, count, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "private metadata"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 30.1, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 120.1, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
        ]
        for i in 0..<count {
            context.setFillColor(gray: i == 0 ? 1 : 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try #require(context.makeImage())
            CGImageDestinationAddImage(encoder, image, animated ? nil : metadata as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    private func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func shade(_ image: ReceiptImage, x: CGFloat, y: CGFloat) throws -> UInt8 {
        let source = try #require(CGImageSourceCreateWithData(image.jpeg as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let rect = CGRect(
            x: x * CGFloat(decoded.width), y: y * CGFloat(decoded.height), width: 1, height: 1)
        let pixel = try #require(decoded.cropping(to: rect))
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).load(as: UInt8.self)
    }
}
