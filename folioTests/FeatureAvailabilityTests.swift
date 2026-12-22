import Foundation
import Testing

@testable import folio

struct FeatureAvailabilityTests {
    @Test func pictureChecksDistinguishConsentAndBudgetWithoutAServerCall() throws {
        let binding = UUID()
        let endpoint = try ModelEndpoint(wire: .chat, baseURL: "https://model.example.invalid", model: "test-vision")
        let service = ModelProfile(id: UUID(), endpoint: endpoint)
        var month = ModelMonth(now: Date())
        month.limit = 3
        month.attempts = 1
        var permission = ModelPermission(profileID: service.id, binding: binding, fields: .counts)
        func check(_ count: Int, ledger: UUID? = nil) -> ReceiptAvailability {
            let settings = ModelPreferences(version: UUID(), profiles: [service], permission: permission, month: month)
            return .check(settings: settings, binding: ledger ?? binding, imageCount: count)
        }
        #expect(ReceiptAvailability.check(settings: nil, binding: binding, imageCount: 1) == .unreadable)
        #expect(check(1) == .imagesDisabled)
        permission.allowsReceiptImages = true
        #expect(check(1, ledger: UUID()) == .noPermission)
        #expect(check(2) == .ready(service))
        #expect(check(3) == .insufficient(remaining: 2))
        month.attempts = 3
        #expect(check(1) == .insufficient(remaining: 0))
    }

    @Test func localGrantsNeverImplyShortcutsDelivery() {
        let both: Set<PaymentNoticeOrigin> = [.alipay, .cmb]
        #expect(NoticeAvailability.check(sources: both, failed: false, supportsTrigger: false) == .manualOnly)
        #expect(NoticeAvailability.check(sources: [], failed: false, supportsTrigger: true) == .notAllowed)
        #expect(NoticeAvailability.check(sources: [.cmb, .boc], failed: false, supportsTrigger: true) == .singleSide)
        #expect(NoticeAvailability.check(sources: both, failed: true, supportsTrigger: true) == .unreadable)
        #expect(NoticeAvailability.check(sources: both, failed: false, supportsTrigger: true) == .bothSides)
        #expect(NoticeAvailability.bothSides.guidance.contains("无法检查"))
    }
}
