import Foundation
import Testing

@testable import folio

struct AmountTests {
    @Test func decimalTextToFenIsExact() {
        #expect(Yuan.parse(" 16.80 ") == 1_680)
        #expect(Yuan.parse("8.1") == 810)
        #expect(Yuan.parse(".01") == 1)
        #expect(Yuan.parse("0") == 0)
        #expect(Yuan.parse("92233720368547758.07") == Int64.max)
        #expect(Yuan.format(998_320) == "¥9,983.20")
        #expect(Yuan.format(-9) == "−¥0.09")
        #expect(Yuan.format(.min) == "−¥92,233,720,368,547,758.08")
    }

    @Test(arguments: ["", " ", ".", "-0.1", "1.525", "1.2.3", "1e3", "3,14", "nan", "92233720368547758.08"])
    func invalidOrAmbiguousInputIsNeverRounded(_ text: String) {
        #expect(Yuan.parse(text) == nil)
    }

    @Test func dayBoundaryUsesLocalCalendar() throws {
        let instant = Date(timeIntervalSince1970: 60_000)
        #expect(BusinessDay.local(instant, timeZone: try #require(TimeZone(secondsFromGMT: 0))) == "1970-01-01")
        #expect(BusinessDay.local(instant, timeZone: try #require(TimeZone(secondsFromGMT: 28_800))) == "1970-01-02")
    }
}
