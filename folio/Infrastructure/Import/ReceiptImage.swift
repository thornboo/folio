import CoreGraphics
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// The JPEG is both the preview and the only image to send. OCR stays local.
/// The ledger retains the source digest for deduplication after import.
struct ReceiptImage: Identifiable, Sendable {
    let id: UUID
    let jpeg: Data
    let fingerprint: String
    let text: [String]
    let redactions: Int
    let inspected: Bool
}

enum ReceiptImageProcessor {
    static let maximumInputBytes = 16 * 1024 * 1024
    static let maximumJPEGBytes = 1_572_864
    private static let maximumEdge = 1920
    private static let maskPadding: CGFloat = 4
    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    enum Failure: LocalizedError {
        case size, invalid, mask

        var errorDescription: String? {
            switch self {
            case .size: "图片过大，请裁剪后重试。每张原图最多 16 MB。"
            case .invalid: "无法读取这张图片。请选择清晰的单张静态图片。"
            case .mask: "无法添加遮挡，请在图片内重新选择区域。"
            }
        }
    }

    /// Bounding boxes throughout the scanner use Vision's lower-left origin.
    typealias Fragment = (text: String, box: CGRect)

    struct Scan {
        var fragments: [Fragment]
        var codes: [CGRect]
        var reliable = true
    }

    @concurrent
    static func prepare(_ data: Data) async throws -> ReceiptImage {
        try autoreleasepool { try process(data, scan: inspect) }
    }

    static func process(_ data: Data, scan: (CGImage) throws -> Scan) throws -> ReceiptImage {
        try Task.checkCancellation()
        let image = try thumbnail(data)
        try Task.checkCancellation()
        let result: Scan
        do {
            result = try scan(image)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            result = Scan(fragments: [], codes: [], reliable: false)
        }
        try Task.checkCancellation()

        let ordered = rows(result.fragments)
        let lines = ordered.map { $0.map(\.text).joined(separator: " ") }
        var masks = result.codes
        var redactions = masks.count
        var remaining = 0
        for (index, row) in ordered.enumerated() {
            let line = lines[index]
            if remaining > 0, startsReceiptField(line) { remaining = 0 }
            if sensitive(line) { remaining = max(remaining, 1 + continuationRows(after: line)) }
            guard remaining > 0 else { continue }
            remaining -= 1

            // Protect gaps and values missed by OCR, including text past the
            // last recognized box. Keep counting individual hidden fragments.
            let band = row.reduce(CGRect.null) { $0.union($1.box) }
            var bottom = band.minY
            if remaining > 0 {
                // An unreadable value can sit between a label and the next
                // observation. Extend at most one line plus its spacing.
                var limit: CGFloat = 0
                if index + 1 < ordered.count, let top = ordered[index + 1].map(\.box.maxY).max() {
                    // Leave room for the pixel padding and rounding in render.
                    limit = top + (maskPadding + 1) / CGFloat(image.height)
                }
                bottom = min(bottom, max(limit, bottom - 2 * band.height))
            }
            masks.append(CGRect(x: 0, y: bottom, width: 1, height: band.maxY - bottom))
            redactions += row.count
        }
        let jpeg = try render(image, masks: masks)
        try Task.checkCancellation()
        return ReceiptImage(
            id: UUID(), jpeg: jpeg, fingerprint: StatementValues.hash(data),
            text: result.reliable ? lines : [], redactions: redactions, inspected: !lines.isEmpty)
    }

    /// The caller supplies coordinates relative to the displayed image (not
    /// the letterbox around it). A new preview cannot reuse the old OCR proof.
    static func covering(_ image: ReceiptImage, normalized rect: CGRect) throws -> ReceiptImage {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite,
            rect.size.height.isFinite, rect.size.width > 0, rect.size.height > 0
        else { throw Failure.mask }
        let clipped = rect.intersection(unit)
        guard !clipped.isNull, !clipped.isEmpty else { throw Failure.mask }
        let mask = CGRect(
            x: clipped.minX, y: 1 - clipped.maxY, width: clipped.width, height: clipped.height)
        let jpeg = try render(thumbnail(image.jpeg), masks: [mask])
        return ReceiptImage(
            id: UUID(), jpeg: jpeg, fingerprint: image.fingerprint, text: [],
            redactions: image.redactions + 1, inspected: image.inspected)
    }

    private static func thumbnail(_ data: Data) throws -> CGImage {
        guard data.count <= maximumInputBytes else { throw Failure.size }
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        let formats: [UTType] = [.jpeg, .png, .heic, .heif, .gif, .webP]
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, noCache),
            let type = CGImageSourceGetType(source),
            formats.contains(where: { $0.identifier == type as String }),
            CGImageSourceGetCount(source) == 1,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw Failure.invalid }
        guard (1...32_768).contains(width), (1...32_768).contains(height), width * height <= 64_000_000
        else {
            throw Failure.size
        }
        // Always decode the main pixels. Embedded thumbnails can be stale or
        // represent an uncropped version of the selected receipt.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumEdge, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
            max(image.width, image.height) <= maximumEdge
        else { throw Failure.invalid }
        return image
    }

    private static func inspect(_ image: CGImage) throws -> Scan {
        let reader = VNRecognizeTextRequest()
        reader.recognitionLevel = .accurate
        reader.recognitionLanguages = ["zh-Hans", "en-US"]
        reader.usesLanguageCorrection = false
        let barcodes = VNDetectBarcodesRequest()
        #if targetEnvironment(simulator)
            // Some simulator runtimes advertise a barcode accelerator they cannot
            // initialize. Keep the privacy scan enabled on a supported CPU.
            for (stage, devices) in try barcodes.supportedComputeStageDevices {
                if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                    barcodes.setComputeDevice(cpu, for: stage)
                }
            }
        #endif
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([reader, barcodes])
        guard let text = reader.results, let codes = barcodes.results else { throw Failure.invalid }
        var result = Scan(fragments: [], codes: codes.map(\.boundingBox))
        for observation in text {
            guard let best = observation.topCandidates(1).first, let value = cleaned(best.string) else {
                result.codes.append(observation.boundingBox)
                result.reliable = false
                continue
            }
            // Weak readings may still identify sensitive regions. They must
            // not corroborate the model's claims for automatic posting.
            if best.confidence < 0.5 { result.reliable = false }
            result.fragments.append((value, observation.boundingBox))
        }
        return result
    }

    /// A label and its value are often separate observations at nearly the
    /// same height. Mask the whole row, including values split into fragments.
    private static func rows(_ pieces: [Fragment]) -> [[Fragment]] {
        var result = [[Fragment]]()
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let anchor = result.last?.first?.box,
                abs(piece.box.midY - anchor.midY) <= min(piece.box.height, anchor.height) * 0.5
            {
                result[result.count - 1].append(piece)
            } else {
                result.append([piece])
            }
        }
        return result.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    private static let labels = [
        "交易单号", "订单号", "单据号", "交易编号", "交易号", "流水号", "退款单号", "商户单号", "商家单号",
        "支付单号", "退款编号", "商户编号", "商户号", "账号", "帐号", "卡号", "尾号", "手机号", "电话", "邮箱", "地址",
        "联系人", "姓名", "收件人", "收货人", "证件", "身份证", "微信号", "验证码", "付款码", "orderid", "transactionid", "cardno",
    ]

    private static func normalized(_ line: String) -> String {
        (line as NSString).precomposedStringWithCompatibilityMapping
            .filter { !$0.isWhitespace }.lowercased()
    }

    private static func continuationRows(after line: String) -> Int {
        let field = normalized(line).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        if field.contains("地址") { return field.hasSuffix("地址") ? 2 : 1 }
        return labels.contains(where: field.hasSuffix) ? 1 : 0
    }

    private static func startsReceiptField(_ line: String) -> Bool {
        let value = normalized(line)
        let fields = [
            "实付", "实际付款", "实际支付", "金额", "支付金额", "付款金额", "退款金额", "交易金额", "优惠",
            "交易时间", "付款时间", "支付时间", "退款时间", "支付方式", "付款方式", "交易状态", "支付平台", "商户名称",
        ]
        if fields.contains(where: value.hasPrefix) { return true }
        return value.range(
            of: #"^[-+−]?(?:¥\d[\d,]*(?:\.\d{1,2})?|\d[\d,]*\.\d{1,2})元?$"#,
            options: .regularExpression) != nil
    }

    static func sensitive(_ line: String) -> Bool {
        let compact = normalized(line)
        if compact.contains("@") || compact.contains("://") || labels.contains(where: compact.contains) { return true }
        // Leave labelled timestamps legible, but mask long digit runs even if
        // OCR inserted spaces, punctuation or parentheses between their groups.
        let withoutDates = compact.replacingOccurrences(
            of:
                #"(?<!\d)(?:19|20)\d{2}[-年./]\d{1,2}[-月./]\d{1,2}日?(?:t?\d{1,2}:\d{2}(?::\d{2})?)?(?!\d)"#,
            with: "_", options: .regularExpression)
        if withoutDates.range(of: #"\d(?:[-()·]*\d){5,}"#, options: .regularExpression) != nil { return true }
        return withoutDates.split(whereSeparator: { !$0.isASCII || !$0.isLetter && !$0.isNumber })
            .contains { $0.count >= 10 && $0.count(where: \.isNumber) >= 4 }
    }

    /// Re-rasterizing onto opaque sRGB discards the original metadata, alpha
    /// channel, embedded thumbnail and any auxiliary frames.
    private static func render(_ image: CGImage, masks: [CGRect]) throws -> Data {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.invalid }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        context.setFillColor(gray: 0, alpha: 1)
        for box in masks {
            let pixels = box.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
            let clipped = pixels.insetBy(dx: -maskPadding, dy: -maskPadding).integral.intersection(bounds)
            guard !clipped.isNull, !clipped.isEmpty else { throw Failure.mask }
            context.fill(clipped)
        }
        guard let flattened = context.makeImage() else { throw Failure.invalid }
        for quality in [0.86, 0.72, 0.55, 0.4] {
            try Task.checkCancellation()
            let data = NSMutableData()
            guard
                let encoder = CGImageDestinationCreateWithData(
                    data, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw Failure.invalid }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
                kCGImageDestinationEmbedThumbnail: false,
            ]
            CGImageDestinationAddImage(encoder, flattened, options as CFDictionary)
            guard CGImageDestinationFinalize(encoder) else { throw Failure.invalid }
            if data.length <= maximumJPEGBytes { return data as Data }
        }
        throw Failure.size
    }
}
