import Foundation
import Testing

@testable import folio

struct CreditCycleTests {
    @Test func purchasesUseTheFirstOpenCycle() {
        #expect(CreditCycle.closingDay(for: "2026-12-09", statementDay: 10) == "2026-12-10")
        #expect(CreditCycle.closingDay(for: "2026-12-10", statementDay: 10) == "2026-12-10")
        #expect(CreditCycle.closingDay(for: "2026-12-11", statementDay: 10) == "2027-01-10")
        #expect(CreditCycle.closingDay(for: "2026-12-10", statementDay: 10, after: "2026-12-10") == "2027-01-10")
        #expect(CreditCycle.closingDay(for: "2026-11-12", statementDay: 10, after: "2027-01-12") == "2027-02-10")
        #expect(CreditCycle.closingDay(for: "2027-03-05", statementDay: 10, after: "2026-12-10") == "2027-03-10")
    }

    @Test func shortMonthsClampOnlyTheAffectedCycle() {
        #expect(CreditCycle.closingDay(for: "2026-02-16", statementDay: 31) == "2026-02-28")
        #expect(CreditCycle.closingDay(for: "2028-02-29", statementDay: 30) == "2028-02-29")
        #expect(CreditCycle.closingDay(for: "2028-02-29", statementDay: 31, after: "2028-02-29") == "2028-03-31")
        #expect(CreditCycle.dueDay(for: "2026-02-14", paymentDay: 29) == "2026-02-28")
        #expect(CreditCycle.dueDay(for: "2028-02-14", paymentDay: 31) == "2028-02-29")
        #expect(CreditCycle.dueDay(for: "2026-02-28", paymentDay: 30) == "2026-03-30")
        #expect(CreditCycle.dueDay(for: "2026-04-01", paymentDay: 31) == "2026-04-30")
    }

    @Test func paymentIsAlwaysLaterThanTheActualClosing() {
        #expect(CreditCycle.dueDay(for: "2026-03-03", paymentDay: 15) == "2026-03-15")
        #expect(CreditCycle.dueDay(for: "2026-03-15", paymentDay: 15) == "2026-04-15")
        #expect(CreditCycle.dueDay(for: "2026-12-25", paymentDay: 9) == "2027-01-09")
        #expect(CreditCycle.dueDay(for: "9999-12-31", paymentDay: 1) == nil)
    }

    @Test func invalidDatesAndSettingsDoNotRollOver() {
        for value in ["", "0000-01-01", "2026-2-01", "2026-02-29", "2026-04-31", "2026-13-01", "2026-01-00"] {
            #expect(CreditCycle.date(value) == nil)
            #expect(CreditCycle.closingDay(for: value, statementDay: 1) == nil)
            #expect(CreditCycle.closingDay(for: "2026-12-01", statementDay: 1, after: value) == nil)
            #expect(CreditCycle.dueDay(for: value, paymentDay: 1) == nil)
        }
        for value in [0, 32, -1] {
            #expect(CreditCycle.closingDay(for: "2026-12-01", statementDay: value) == nil)
            #expect(CreditCycle.dueDay(for: "2026-12-01", paymentDay: value) == nil)
        }
    }

    @Test func datePickerUsesTheStartOfTheRequestedLocalDay() throws {
        let east = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let west = try #require(TimeZone(secondsFromGMT: -8 * 3600))
        let first = try #require(CreditCycle.date("2026-12-01", timeZone: east))
        let second = try #require(CreditCycle.date("2026-12-01", timeZone: west))
        #expect(BusinessDay.local(first.addingTimeInterval(-1), timeZone: east) == "2026-11-30")
        #expect(BusinessDay.local(second, timeZone: west) == "2026-12-01")
        #expect(second.timeIntervalSince(first) == 16 * 3600)
    }
}
