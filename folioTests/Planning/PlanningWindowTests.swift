import Testing

@testable import folio

struct PlanningWindowTests {
    @Test func rollingIncludesTodayAndOverdueAmountsButExcludesTheBoundary() throws {
        let window = try #require(PlanningWindow(today: "2026-12-15", cadence: .rolling))
        #expect(window.today == "2026-12-15")
        #expect(window.endExclusive == "2027-01-14")
        #expect(window.days == 30)
        #expect(!window.usesPayday)
        #expect(!window.expiredPayday)
        #expect(window.includes("2026-10-01"))
        #expect(window.includes("2026-12-15"))
        #expect(window.includes("2027-01-13"))
        #expect(!window.includes("2027-01-14"))
        #expect(!window.includes("2027-01-15"))
        #expect(!window.includes("2026-02-29"))
        #expect(!window.includes(""))
    }

    @Test func monthlyPaydayIsStrictlyAfterToday() throws {
        let window = try #require(PlanningWindow(today: "2026-12-10", cadence: .monthly(10)))
        #expect(window.endExclusive == "2027-01-10")
        #expect(window.days == 31)
        #expect(window.usesPayday)
        #expect(!window.expiredPayday)
        #expect(!window.includes("2027-01-10"))
        let tomorrow = try #require(PlanningWindow(today: "2026-12-09", cadence: .monthly(10)))
        #expect(tomorrow.days == 1)
        #expect(tomorrow.includes("2026-12-09"))
        #expect(!tomorrow.includes("2026-12-10"))
    }

    @Test func shortMonthsClampWithoutChangingTheRecurringDay() throws {
        let february = try #require(PlanningWindow(today: "2027-01-31", cadence: .monthly(31)))
        #expect(february.endExclusive == "2027-02-28")
        #expect(february.days == 28)
        #expect(PlanningWindow.nextMonthly(after: february.endExclusive, day: 31) == "2027-03-31")
        let leap = try #require(PlanningWindow(today: "2028-01-31", cadence: .monthly(31)))
        #expect(leap.endExclusive == "2028-02-29")
        #expect(leap.days == 29)
        #expect(PlanningWindow.nextMonthly(after: leap.endExclusive, day: 31) == "2028-03-31")
        #expect(PlanningWindow.nextMonthly(after: "2028-03-31", day: 31) == "2028-04-30")
    }

    @Test func oneTimePaydayAcceptsFutureDatesBeyondThirtyDays() throws {
        let window = try #require(PlanningWindow(today: "2028-01-31", cadence: .once("2028-03-02")))
        #expect(window.endExclusive == "2028-03-02")
        #expect(window.days == 31)
        #expect(window.usesPayday)
        #expect(!window.expiredPayday)
        #expect(window.includes("2028-02-29"))
        #expect(!window.includes("2028-03-02"))
    }

    @Test func oneTimePaydayExpiresOnItsOwnDate() throws {
        for payday in ["2028-01-31", "2028-02-01"] {
            let window = try #require(PlanningWindow(today: "2028-02-01", cadence: .once(payday)))
            #expect(window.endExclusive == "2028-03-02")
            #expect(window.days == 30)
            #expect(!window.usesPayday)
            #expect(window.expiredPayday)
        }
    }

    @Test func invalidInputsCannotSilentlyBecomeRollingWindows() {
        for day in ["", "2027-2-03", "2027-02-29", "2027-04-31"] {
            #expect(PlanningWindow(today: day, cadence: .rolling) == nil)
            #expect(PlanningWindow(today: "2027-04-02", cadence: .once(day)) == nil)
            #expect(PlanningWindow.nextMonthly(after: day, day: 1) == nil)
        }
        for day in [-1, 0, 32] {
            #expect(PlanningWindow(today: "2027-04-02", cadence: .monthly(day)) == nil)
            #expect(PlanningWindow.nextMonthly(after: "2027-04-02", day: day) == nil)
        }
        #expect(PlanningWindow(today: "9999-12-29", cadence: .rolling) == nil)
    }
}
