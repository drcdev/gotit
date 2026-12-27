import Foundation
import Testing
@testable import GotIt

/// Every date here is worked out from Monday 2 March 2026 unless the test says otherwise.
struct SpokenDateResolverTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }()

    private let resolver = SpokenDateResolver(calendar: calendar)

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// The day the words mean, as "2026-03-06", or "none".
    private func resolve(
        _ words: String, on spoken: Date = day(2026, 3, 2).addingTimeInterval(10 * 3600), as role: SpokenDateResolver.Role = .due
    ) -> String {
        guard let date = resolver.day(for: words, spoken: spoken, role: role) else { return "none" }
        let parts = Self.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        #expect(parts.hour == 0 && parts.minute == 0, "a day is given as its first moment")
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    @Test(arguments: [
        ("today", "2026-03-02"), ("tonight", "2026-03-02"), ("this afternoon", "2026-03-02"),
        ("by end of day", "2026-03-02"), ("by the end of the day", "2026-03-02"), ("by 5 pm", "2026-03-02"),
        ("at 3 p.m.", "2026-03-02"), ("in an hour", "2026-03-02"), ("before noon", "2026-03-02"),
        ("tomorrow", "2026-03-03"), ("tomorrow morning", "2026-03-03"), ("first thing tomorrow", "2026-03-03"),
        ("by 9 am tomorrow", "2026-03-03"), ("the day after tomorrow", "2026-03-04"),
    ])
    func daysNearToday(words: String, expected: String) {
        #expect(resolve(words) == expected)
    }

    @Test(arguments: [
        ("Friday", "2026-03-06"), ("by Friday", "2026-03-06"), ("on Thursday", "2026-03-05"),
        ("this Friday", "2026-03-06"), ("end of day Friday", "2026-03-06"), ("Friday at 3 pm", "2026-03-06"),
        ("first thing Wednesday", "2026-03-04"),
        // Said on a Monday, "Monday" is a week away.
        ("on Monday", "2026-03-09"),
        // "Next" skips a day that is still to come this week.
        ("next Friday", "2026-03-13"), ("by next Wednesday", "2026-03-11"), ("next Monday", "2026-03-09"),
        ("Friday of next week", "2026-03-13"), ("Tuesday next week", "2026-03-10"),
    ])
    func weekdays(words: String, expected: String) {
        #expect(resolve(words) == expected)
    }

    @Test(arguments: [
        ("the fifteenth", "2026-03-15"), ("on the 20th", "2026-03-20"), ("by the tenth", "2026-03-10"),
        ("the thirty-first", "2026-03-31"), ("the twenty second", "2026-03-22"),
        ("for the week of the twentieth", "2026-03-20"),
        // Today counts, and a day already gone this month means next month's.
        ("the 2nd", "2026-03-02"), ("the 1st", "2026-04-01"),
    ])
    func daysOfTheMonth(words: String, expected: String) {
        #expect(resolve(words) == expected)
    }

    @Test(arguments: [
        ("March twelfth", "2026-03-12"), ("March 12th", "2026-03-12"), ("on March 12", "2026-03-12"),
        ("the 12th of March", "2026-03-12"), ("12 March", "2026-03-12"), ("Mar 12", "2026-03-12"),
        ("before it expires on April first", "2026-04-01"), ("May 5th", "2026-05-05"),
        ("Monday, March 9th", "2026-03-09"), ("March the 31st", "2026-03-31"),
        // A date that has gone by this year means next year's.
        ("March 1st", "2027-03-01"), ("January 5th", "2027-01-05"),
        ("April 1st, 2028", "2028-04-01"), ("June 2027", "2027-06-30"),
        // A month on its own is due by its last day.
        ("by the end of March", "2026-03-31"), ("in May", "2026-05-31"), ("in January", "2027-01-31"),
        ("mid April", "2026-04-15"), ("early June", "2026-06-01"),
    ])
    func namedDates(words: String, expected: String) {
        #expect(resolve(words) == expected)
    }

    @Test(arguments: [
        ("in two weeks", "2026-03-16"), ("in 3 days", "2026-03-05"), ("in a week", "2026-03-09"),
        ("in a couple of days", "2026-03-04"), ("two weeks from now", "2026-03-16"),
        ("a week from Friday", "2026-03-13"), ("within the next ten days", "2026-03-12"),
        ("in a month", "2026-04-02"), ("in two days' time", "2026-03-04"), ("three days from tomorrow", "2026-03-06"),
        ("in twenty one days", "2026-03-23"),
    ])
    func amountsOfTime(words: String, expected: String) {
        #expect(resolve(words) == expected)
    }

    @Test(arguments: [
        ("this week", "2026-03-06", "2026-03-02"), ("by the end of the week", "2026-03-06", "2026-03-06"),
        ("next week", "2026-03-13", "2026-03-09"), ("early next week", "2026-03-09", "2026-03-09"),
        ("the end of next week", "2026-03-13", "2026-03-13"), ("the week after next", "2026-03-20", "2026-03-16"),
        ("this weekend", "2026-03-08", "2026-03-07"), ("next weekend", "2026-03-15", "2026-03-14"),
        ("by the end of the month", "2026-03-31", "2026-03-31"), ("this month", "2026-03-31", "2026-03-02"),
        ("the last day of the month", "2026-03-31", "2026-03-31"),
        ("next month", "2026-04-30", "2026-04-01"), ("the end of next month", "2026-04-30", "2026-04-30"),
        ("the middle of next month", "2026-04-15", "2026-04-15"),
        ("by the end of the quarter", "2026-03-31", "2026-03-31"), ("next quarter", "2026-06-30", "2026-04-01"),
        ("by the end of the year", "2026-12-31", "2026-12-31"), ("next year", "2027-12-31", "2027-01-01"),
        ("in April", "2026-04-30", "2026-04-01"), ("in March", "2026-03-31", "2026-03-02"),
    ])
    func stretchesOfTimeAreDueAtTheirEndAndStartAtTheirBeginning(words: String, due: String, start: String) {
        #expect(resolve(words, as: .due) == due)
        #expect(resolve(words, as: .start) == start)
    }

    @Test(arguments: [
        "", "soon", "at some point", "someday", "before we go live", "more budget", "as soon as possible",
        "two days before the meeting", "for two weeks", "every two weeks", "when I may have time",
        "the second draft", "in a second", "first thing", "later",
        // Looking backwards is not when something is due.
        "yesterday", "last Friday", "two weeks ago", "last month",
        // There is no such day.
        "February 30th",
    ])
    func wordsThatNameNoDayGiveNothing(words: String) {
        #expect(resolve(words) == "none")
    }

    /// Said on Wednesday 18 March 2026, with half the month and half the week gone.
    @Test(arguments: [
        // A day of another month.
        ("the 20th of next month", "2026-04-20"), ("the first of next month", "2026-04-01"),
        ("the 25th of this month", "2026-03-25"), ("the first day of next month", "2026-04-01"),
        // A start or a middle that has gone by means the next one.
        ("at the start of the month", "2026-04-01"), ("the beginning of the month", "2026-04-01"),
        ("start of the quarter", "2026-04-01"), ("the beginning of the year", "2027-01-01"),
        ("the middle of the month", "2026-04-15"), ("start of the week", "2026-03-23"),
        // Hours are counted, not taken to mean today.
        ("within 48 hours", "2026-03-20"), ("in 24 hours", "2026-03-19"), ("in two hours", "2026-03-18"),
        // Counted from another day.
        ("two days before Friday", "2026-03-18"), ("the day before Friday", "2026-03-19"),
        ("a week from next Friday", "2026-04-03"), ("a week before March 30th", "2026-03-23"),
        ("Friday after next", "2026-03-27"), ("Friday week", "2026-03-27"), ("a week on Monday", "2026-03-30"),
        ("this time next week", "2026-03-25"),
        // A length of time after a day is not part of the day.
        ("next Monday for two weeks", "2026-03-23"), ("starting next Monday for three days", "2026-03-23"),
        ("over the next couple of weeks", "2026-04-01"), ("in a fortnight", "2026-04-01"),
        // Wanted before a stretch of time, not by the end of it.
        ("by next year", "2027-01-01"), ("by next month", "2026-04-01"), ("by the weekend", "2026-03-21"),
        ("between Monday and Wednesday", "2026-03-25"), ("Thursday or Friday at the latest", "2026-03-20"),
        ("next March", "2027-03-31"), ("March twenty twenty seven", "2027-03-31"),
        ("by end of business", "2026-03-18"),
    ])
    func harderPhrases(words: String, expected: String) {
        #expect(resolve(words, on: Self.day(2026, 3, 18).addingTimeInterval(10 * 3600)) == expected)
    }

    /// Words this does not work out are left without a date. A wrong day would be worse.
    @Test(arguments: [
        "first", "first of all", "at the first opportunity", "the first one", "the second milestone", "one second",
        "the first Monday of next month", "the third Friday", "the first week of April",
        "by the end of the second quarter", "the second quarter", "for 5 minutes", "every 2 hours",
        "the start of this month", "two weeks before March 30th", "in a few days", "by 5", "Q3",
    ])
    func phrasesLeftWithoutADate(words: String) {
        #expect(resolve(words, on: Self.day(2026, 3, 18).addingTimeInterval(10 * 3600)) == "none")
    }

    @Test func aDayThatTheMonthDoesNotHaveIsNotMovedToAnother() {
        // Said on 31 January. February has no 31st.
        #expect(resolve("the 31st of next month", on: Self.day(2026, 1, 31)) == "none")
        #expect(resolve("the 28th of next month", on: Self.day(2026, 1, 31)) == "2026-02-28")
    }

    @Test func aRangeOfDaysStartsOnTheFirstAndIsDueOnTheLast() {
        let wednesday = Self.day(2026, 3, 18)
        #expect(resolve("between Monday and Wednesday", on: wednesday, as: .start) == "2026-03-23")
        #expect(resolve("between Monday and Wednesday", on: wednesday, as: .due) == "2026-03-25")
    }

    @Test func countsFromTheDayTheWordsWereSaid() {
        // Friday 6 March.
        let friday = Self.day(2026, 3, 6)
        #expect(resolve("tomorrow", on: friday) == "2026-03-07")
        #expect(resolve("by Friday", on: friday) == "2026-03-13")
        #expect(resolve("next Monday", on: friday) == "2026-03-09")
        #expect(resolve("this week", on: friday) == "2026-03-06")
        // By Saturday this week's Friday has gone, and nothing is due in the past.
        #expect(resolve("this week", on: Self.day(2026, 3, 7)) == "2026-03-07")
        #expect(resolve("this weekend", on: Self.day(2026, 3, 8)) == "2026-03-08")
    }

    @Test func crossesMonthsAndYears() {
        // February has no 30th, so the next one is in March.
        #expect(resolve("the 30th", on: Self.day(2026, 1, 31)) == "2026-03-30")
        let newYearsEve = Self.day(2026, 12, 31)
        #expect(resolve("tomorrow", on: newYearsEve) == "2027-01-01")
        #expect(resolve("next month", on: newYearsEve) == "2027-01-31")
        #expect(resolve("January 5th", on: newYearsEve) == "2027-01-05")
        #expect(resolve("the end of the quarter", on: newYearsEve) == "2026-12-31")
        #expect(resolve("next quarter", on: newYearsEve) == "2027-03-31")
    }

    @Test func aWeekThatStartsOnMondayIsRespected() {
        var european = Self.calendar
        european.firstWeekday = 2
        let resolver = SpokenDateResolver(calendar: european)
        // Sunday 8 March still belongs to the week that began on Monday the 2nd.
        let sunday = Self.day(2026, 3, 8)
        #expect(resolver.day(for: "next week", spoken: sunday, role: .start) == Self.day(2026, 3, 9))
        #expect(resolver.day(for: "next Tuesday", spoken: Self.day(2026, 3, 2), role: .due) == Self.day(2026, 3, 10))
    }
}
