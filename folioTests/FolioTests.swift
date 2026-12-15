import Foundation
import Testing

@Test func appDisplayName() {
    let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
    #expect(displayName == "folio")
}
