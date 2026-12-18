import SwiftUI

struct ReceiptMaskView: View {
    let image: ReceiptImage
    let number: Int
    let save: (ReceiptImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var edited: ReceiptImage?
    @State private var working: Task<Void, Never>?
    @State private var failed = false
    @GestureState private var selection: CGRect?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let preview = UIImage(data: (edited ?? image).jpeg) {
                    Image(uiImage: preview)
                        .resizable().scaledToFit()
                        .overlay {
                            GeometryReader { geometry in
                                ZStack(alignment: .topLeading) {
                                    Color.clear
                                    if let rect = selection {
                                        Rectangle().fill(.black)
                                            .overlay { Rectangle().strokeBorder(FolioTheme.accent, lineWidth: 2) }
                                            .frame(width: rect.width, height: rect.height)
                                            .offset(x: rect.minX, y: rect.minY)
                                    }
                                }
                                .contentShape(Rectangle())
                                .gesture(maskGesture(size: geometry.size))
                            }
                        }
                        .allowsHitTesting(working == nil && phase == .active)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("第 \(number) 张账单预览")
                        .accessibilityIdentifier("receipts.mask.image")
                } else {
                    ContentUnavailableView("图片暂时无法显示", systemImage: "photo.badge.exclamationmark")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("拖动框选要遮挡的内容", systemImage: "rectangle.dashed")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if working != nil {
                            ProgressView()
                        } else if edited != nil {
                            Button("还原") { edited = nil }
                                .accessibilityIdentifier("receipts.mask.reset")
                        }
                    }
                    if failed {
                        Text("未能添加遮挡，请重新框选。").foregroundStyle(FolioTheme.danger)
                    }
                    Text("请检查姓名、账号和二维码等敏感信息。手动遮挡后该笔不会自动入账。原图保持不变。")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .padding(16)
                .background(FolioTheme.card, in: .rect(cornerRadius: FolioRadius.card))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .navigationTitle("第 \(number) 张 · 检查图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("receipts.mask.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if let edited { save(edited) }
                        dismiss()
                    }
                    .disabled(working != nil || selection != nil || phase != .active)
                    .accessibilityIdentifier("receipts.mask.done")
                }
            }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: phase) {
            if phase == .background {
                working?.cancel()
                edited = nil
                dismiss()
            }
        }
        .onDisappear { working?.cancel() }
    }

    /// The overlay is inside the image's fit bounds, so the letterboxing never
    /// participates in gesture coordinates, including after device rotation.
    private func maskGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($selection) { drag, rect, _ in
                rect = Self.bounds(drag, in: size)
            }
            .onEnded { drag in
                guard working == nil, let rect = Self.bounds(drag, in: size),
                    rect.width >= 2, rect.height >= 2
                else { return }
                let normalized = rect.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
                let current = edited ?? image
                failed = false
                working = Task {
                    defer { working = nil }
                    do {
                        let next = try await coverReceipt(current, rect: normalized)
                        guard !Task.isCancelled, phase == .active else { return }
                        edited = next
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
            }
    }

    private static func bounds(_ drag: DragGesture.Value, in size: CGSize) -> CGRect? {
        let rect = CGRect(
            x: min(drag.startLocation.x, drag.location.x), y: min(drag.startLocation.y, drag.location.y),
            width: abs(drag.translation.width), height: abs(drag.translation.height))
        let clipped = rect.intersection(CGRect(origin: .zero, size: size))
        return clipped.isEmpty ? nil : clipped
    }

}

@concurrent
private func coverReceipt(_ image: ReceiptImage, rect: CGRect) async throws -> ReceiptImage {
    try ReceiptImageProcessor.covering(image, normalized: rect)
}
