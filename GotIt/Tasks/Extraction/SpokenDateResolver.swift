import Foundation

/// Turns the words someone used for a date, such as "by next Friday" or "the fifteenth", into a day.
///
/// The language model is only asked to copy these words out of the transcript.
/// It is unreliable at working out the date itself, so that is done here, where
/// it is repeatable and can be tested. Words that do not name a day give nil
/// rather than a guess.
nonisolated struct SpokenDateResolver: Sendable {
    /// Whether the words say when something begins or when it has to be finished.
    /// A stretch of time such as "next week" begins on its first day and is due on its last working day.
    enum Role: Sendable {
        case start
        case due
    }

    var calendar: Calendar = .current

    /// The day that `words` meant when they were said on `spoken`, at the start of that day.
    func day(for words: String, spoken: Date, role: Role) -> Date? {
        let tokens = Token.read(words)
        guard !tokens.isEmpty else { return nil }
        return Phrase(tokens: tokens, spoken: spoken, role: role, calendar: calendar).day().map(calendar.startOfDay)
    }
}

// MARK: - Words

private nonisolated enum Token: Equatable {
    case word(String)
    /// `ordinal` is true for "12th" and "twelfth", false for "12" and "twelve".
    /// `digits` is true for "12" and "12th", false for "twelve" and "twelfth".
    case number(Int, ordinal: Bool, digits: Bool = false)

    /// Splits `text` into lowercase words, reading numbers whether they came as digits or as words.
    static func read(_ text: String) -> [Token] {
        let words = text.lowercased()
            .replacing("’", with: "").replacing("'", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)

        var tokens: [Token] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            let next = index + 1 < words.count ? words[index + 1] : nil
            index += 1

            if word == "twenty", let next, let decade = Self.tens[next] {
                // "Twenty twenty-seven" is a year.
                let last = index + 1 < words.count ? cardinals[words[index + 1]].flatMap { $0 < 10 ? $0 : nil } : nil
                tokens.append(.number(2000 + decade + (last ?? 0), ordinal: false))
                index += last == nil ? 1 : 2
            } else if let tens = Self.tens[word] {
                // "twenty one" and "twenty first" are one number.
                if let next, let unit = cardinals[next], unit < 10 {
                    tokens.append(.number(tens + unit, ordinal: false))
                    index += 1
                } else if let next, let unit = ordinals[next], unit < 10 {
                    tokens.append(.number(tens + unit, ordinal: true))
                    index += 1
                } else {
                    tokens.append(.number(tens, ordinal: false))
                }
            } else if let value = cardinals[word] {
                tokens.append(.number(value, ordinal: false))
            } else if let value = ordinals[word] {
                tokens.append(.number(value, ordinal: true))
            } else if let value = Int(word) {
                tokens.append(.number(value, ordinal: false, digits: true))
            } else if let value = digitOrdinal(word) {
                tokens.append(.number(value, ordinal: true, digits: true))
            } else {
                tokens.append(.word(word))
            }
        }
        return tokens
    }

    /// The number in "1st", "22nd", "3rd" or "15th".
    private static func digitOrdinal(_ word: String) -> Int? {
        for suffix in ["st", "nd", "rd", "th"] where word.hasSuffix(suffix) {
            return Int(word.dropLast(suffix.count))
        }
        return nil
    }

    private static let cardinals: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]

    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14,
        "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
        "twentieth": 20, "thirtieth": 30,
    ]
}

// MARK: - Meaning

/// One set of date words, and the moment they were said, being worked out.
private nonisolated struct Phrase {
    let tokens: [Token]
    let spoken: Date
    let today: Date
    let role: SpokenDateResolver.Role
    let calendar: Calendar

    init(tokens: [Token], spoken: Date, role: SpokenDateResolver.Role, calendar: Calendar) {
        self.tokens = tokens
        self.spoken = spoken
        self.today = calendar.startOfDay(for: spoken)
        self.role = role
        self.calendar = calendar
    }

    /// Where in a stretch of time the words point, when they say.
    private enum Position {
        case start
        case middle
        case end
    }

    func day() -> Date? {
        // Anything looking backwards is not when a task starts or is due.
        if has("yesterday") || has("ago") { return nil }
        if has("last"), !has(sequence: ["last", "day"]) { return nil }
        // "The first Monday of next month" and "the second quarter" count things this does not work out.
        // A wrong day is worse than none, so they are left alone.
        if countsSomethingElse { return nil }

        // The most exact reading wins: a named date before a weekday, a weekday before "this week".
        // A reading that knows the words but finds no such day, such as 30 February, ends the matter:
        // they are not read some other way instead.
        if let reading = offsetFromAnotherDay() ?? monthDate() { return reading }
        if let found = relativeAmount() ?? tomorrow() { return found }
        if let reading = dayOfMonth() { return reading }
        return weekday() ?? period() ?? todayish()
    }

    // MARK: Readings

    /// "A week from Friday", "two days before March 30th", "the day after tomorrow": a day counted from another.
    /// Nil when the words are not of that kind, and a nil date when they are but the other day is not known.
    private func offsetFromAnotherDay() -> Date?? {
        for index in tokens.indices {
            guard let direction = word(at: index).flatMap({ Self.directions[$0] }),
                  let unit = word(at: index - 1).flatMap({ Self.units[$0] }),
                  let count = amount(endingAt: index - 2)?.value ?? (word(at: index - 2) == "the" ? 1 : nil)
            else { continue }
            let rest = Array(tokens[(index + 1)...])
            // "The week after next" is a week, and is read as one further on.
            if rest.isEmpty || rest == [.word("next")] { continue }

            let other = rest == [.word("now")] || rest == [.word("today")]
                ? today
                : Phrase(tokens: rest, spoken: spoken, role: role, calendar: calendar).day()
            guard let other,
                  let moved = calendar.date(byAdding: unit.component, value: direction * count * unit.count, to: other),
                  moved >= today else { return .some(nil) }
            return moved
        }
        return nil
    }

    /// "March 12th", "the twelfth of March", "March 2028", "the end of March", "in March".
    /// Nil when no month is named, and a nil date when one is but the day does not exist.
    private func monthDate() -> Date?? {
        for index in tokens.indices {
            guard let name = word(at: index), let month = Self.months[name] else { continue }
            if name == "may", !mayIsAMonth(at: index) { continue }

            var day: Int?
            var yearIndex = index + 1
            if let value = dayNumber(at: index + 1) {
                (day, yearIndex) = (value, index + 2)
            } else if word(at: index + 1) == "the", let value = dayNumber(at: index + 2) {
                (day, yearIndex) = (value, index + 3)
            } else if word(at: index - 1) == "of", let value = dayNumber(at: index - 2) {
                day = value
            } else if let value = dayNumber(at: index - 1) {
                day = value
            }
            let year = number(at: yearIndex).flatMap { (2000...2199).contains($0.value) && !$0.ordinal ? $0.value : nil }
            let thisYear = calendar.component(.year, from: today)

            if let day {
                if let year { return .some(date(year: year, month: month, day: day)) }
                // Without a year it is the next time that date comes round.
                if let date = date(year: thisYear, month: month, day: day), date >= today { return date }
                return .some(date(year: thisYear + 1, month: month, day: day))
            }
            // A month on its own is this year's, unless that month is already over.
            // "Next March", said in March, is not the one we are in.
            let isThisMonth = calendar.component(.month, from: today) == month
            let years = year.map { [$0] } ?? (word(at: index - 1) == "next" && isThisMonth ? [thisYear + 1] : [thisYear, thisYear + 1])
            for candidate in years {
                guard let first = date(year: candidate, month: month, day: 1) else { continue }
                if year == nil, lastDay(from: first, months: 1).map({ $0 < today }) != false { continue }
                if let chosen = place(in: first, months: 1, position: position, rolls: false) { return chosen }
            }
        }
        return nil
    }

    /// "In two weeks", "within the next ten days", "in 48 hours", "two days' time".
    private func relativeAmount() -> Date? {
        for index in tokens.indices {
            guard let unit = word(at: index).flatMap({ Self.units[$0] }),
                  let amount = amount(endingAt: index - 1), amount.value > 0 else { continue }
            // Without a lead-in the words are a length of time ("for two weeks", "every two hours"), not a day.
            let leadIn = word(at: amount.start - 1).map(Self.leadIns.contains) ?? false
            let after = word(at: index + 1)
            guard leadIn || after == "time" || after == "out" else { continue }
            // Hours count from the moment they were said: 48 of them is the day after tomorrow.
            let base = unit.component == .hour || unit.component == .minute ? spoken : today
            return calendar.date(byAdding: unit.component, value: amount.value * unit.count, to: base)
        }
        return nil
    }

    private func tomorrow() -> Date? {
        has("tomorrow") ? adding(days: 1, to: today) : nil
    }

    /// "The fifteenth", "on the 20th", "the week of the twentieth", "the 5th of next month".
    /// Nil when the words are not of that kind, and a nil date when they are but there is no such day.
    private func dayOfMonth() -> Date?? {
        for index in tokens.indices {
            guard let value = number(at: index), value.ordinal, (1...31).contains(value.value) else { continue }
            // An ordinal is a day of the month only where a date would go. "First of all", "the second
            // draft" and "at the first opportunity" are counting other things.
            let before = word(at: index - 1)
            guard before == "the" || (value.digits && (index == 0 || before.map(Self.beforeADay.contains) == true))
            else { continue }

            // Which month, when the words say: 0 is this one and 1 the next.
            var month: Int?
            if tokens.indices.contains(index + 1) {
                if word(at: index + 1) == "of" {
                    guard word(at: index + 3) == "month", let which = word(at: index + 2) else { continue }
                    switch which {
                    case "next": month = 1
                    case "this": month = 0
                    case "the": month = nil
                    default: continue
                    }
                } else if let after = word(at: index + 1) {
                    guard Self.afterADay.contains(after) else { continue }
                } else if let after = number(at: index + 1), !(2000...2199).contains(after.value) {
                    // "The first one."
                    continue
                }
            }

            let parts = calendar.dateComponents([.year, .month], from: today)
            guard let year = parts.year, let thisMonth = parts.month else { return .some(nil) }
            // Without a month it is the next time that day comes round, skipping months too short to have it.
            for offset in month.map({ [$0] }) ?? Array(0..<13) {
                let monthIndex = thisMonth - 1 + offset
                if let candidate = date(year: year + monthIndex / 12, month: monthIndex % 12 + 1, day: value.value),
                   candidate >= today {
                    return candidate
                }
            }
            return .some(nil)
        }
        return nil
    }

    /// "Friday", "by Friday", "next Friday", "Friday of next week", "between Monday and Wednesday".
    private func weekday() -> Date? {
        let named = tokens.indices.filter { index in word(at: index).map { Self.weekdays[$0] != nil } ?? false }
        guard let index = named.first, let target = word(at: index).flatMap({ Self.weekdays[$0] }),
              let coming = next(weekday: target) else { return nil }

        var day: Date? = coming
        if has(sequence: ["week", "after", "next"]), let week = week(offsetBy: 2) {
            day = self.day(target, in: week)
        } else if word(at: index + 1) == "after", word(at: index + 2) == "next" {
            // "Friday after next" is the one after the coming one.
            day = adding(days: 7, to: coming)
        } else if word(at: index - 1) == "next" {
            // "Next Friday" said on a Monday means the Friday of next week, not the one four days away.
            let sameWeek = calendar.isDate(coming, equalTo: today, toGranularity: .weekOfYear)
            day = sameWeek ? adding(days: 7, to: coming) : coming
        } else if has(sequence: ["next", "week"]), let nextWeek = week(offsetBy: 1) {
            day = self.day(target, in: nextWeek)
        } else if word(at: index + 1) == "week" || has(sequence: ["week", "on"]) {
            // "Friday week" and "a week on Friday" are the Friday after the coming one.
            day = adding(days: 7, to: coming)
        }
        // Two days named, as in "between Monday and Wednesday": it starts on the first and is due by the second.
        if role == .due, named.count == 2, let day, let later = word(at: named[1]).flatMap({ Self.weekdays[$0] }) {
            return adding(days: (later - target + 7) % 7, to: day)
        }
        return day
    }

    /// "This week", "the end of next month", "this weekend", "the end of the quarter", "next year".
    private func period() -> Date? {
        let isNext = has("next")
        var position = self.position
        guard isNext || has("this") || position != nil || has("weekend") else { return nil }
        // "The start of the month" when the month has started must mean the next one. "The start of this month" cannot.
        let rolls = !isNext && !has("this")
        // "By next month" means before it begins, not by the time it is over.
        if position == nil, isNext, role == .due, has("by") || has("before") { position = .start }

        if has("weekend") {
            // On a Sunday the weekend is already here.
            let isSunday = calendar.component(.weekday, from: today) == 1
            guard var saturday = isSunday ? adding(days: -1, to: today) : next(weekday: 7, countingToday: true) else {
                return nil
            }
            if isNext, let later = adding(days: 7, to: saturday) { saturday = later }
            // It starts on the Saturday and is due by the Sunday, unless it is wanted "by the weekend".
            let beforeIt = has("by") || has("before")
            let chosen = role == .start || beforeIt ? saturday : adding(days: 1, to: saturday)
            return chosen.map { max($0, today) }
        }
        if has("week") {
            let offset = has(sequence: ["week", "after", "next"]) ? 2 : isNext ? 1 : 0
            // "This time next week" is a week from today.
            if has(sequence: ["this", "time"]) { return adding(days: 7 * offset, to: today) }
            guard let week = week(offsetBy: offset) else { return nil }
            switch position {
            case .start, .middle:
                guard let chosen = day(position == .start ? 2 : 4, in: week) else { return nil }
                if chosen >= today { return chosen }
                return rolls ? adding(days: 7, to: chosen) : nil
            case .end:
                return day(6, in: week).map { max($0, today) }
            case nil:
                // Work starts on the Monday and is due by the Friday. "This week" has already started.
                let chosen = role == .due ? day(6, in: week) : offset == 0 ? today : day(2, in: week)
                return chosen.map { max($0, today) }
            }
        }
        if has("month") {
            guard let month = calendar.dateInterval(of: .month, for: today)?.start,
                  let first = calendar.date(byAdding: .month, value: isNext ? 1 : 0, to: month) else { return nil }
            return place(in: first, months: 1, position: position, rolls: rolls)
        }
        if has("quarter") {
            let parts = calendar.dateComponents([.year, .month], from: today)
            guard let year = parts.year, let month = parts.month,
                  let quarter = date(year: year, month: (month - 1) / 3 * 3 + 1, day: 1),
                  let first = calendar.date(byAdding: .month, value: isNext ? 3 : 0, to: quarter) else { return nil }
            return place(in: first, months: 3, position: position, rolls: rolls)
        }
        if has("year") {
            guard let year = calendar.dateInterval(of: .year, for: today)?.start,
                  let first = calendar.date(byAdding: .year, value: isNext ? 1 : 0, to: year) else { return nil }
            return place(in: first, months: 12, position: position, rolls: rolls)
        }
        return nil
    }

    /// "Today", "tonight", "this afternoon", "end of day", "by 5 pm".
    private func todayish() -> Date? {
        if has("today") || has("tonight") || has("eod") || has("cob") || has("noon") || has("midnight") { return today }
        if has("this"), has("morning") || has("afternoon") || has("evening") { return today }
        if has(sequence: ["end", "of", "day"]) || has(sequence: ["end", "of", "the", "day"]) { return today }
        if has(sequence: ["close", "of", "business"]) || has(sequence: ["end", "of", "business"]) { return today }
        if has(sequence: ["close", "of", "play"]) { return today }
        for index in tokens.indices where number(at: index) != nil {
            guard let after = word(at: index + 1) else { continue }
            // A time of day with no day named means today.
            if ["am", "pm", "oclock"].contains(after) { return today }
            if ["a", "p"].contains(after), word(at: index + 2) == "m" { return today }
        }
        return nil
    }

    // MARK: Reading the words

    private var position: Position? {
        if has("end") || has("late") || has("later") || has(sequence: ["last", "day"]) { return .end }
        if has("beginning") || has("start") || has("early") { return .start }
        if has("mid") || has("middle") { return .middle }
        // "The first day of next month."
        let firstDay = tokens.indices.contains { number(at: $0).map { $0.value == 1 && $0.ordinal } == true && word(at: $0 + 1) == "day" }
        return firstDay ? .start : nil
    }

    /// Whether an ordinal is counting weekdays, weeks, quarters or halves, as in "the third Friday".
    private var countsSomethingElse: Bool {
        tokens.indices.contains { index in
            guard number(at: index)?.ordinal == true, let after = word(at: index + 1) else { return false }
            return Self.weekdays[after] != nil || ["week", "weekend", "quarter", "half"].contains(after)
        }
    }

    private func word(at index: Int) -> String? {
        guard tokens.indices.contains(index), case .word(let word) = tokens[index] else { return nil }
        return word
    }

    private func number(at index: Int) -> (value: Int, ordinal: Bool, digits: Bool)? {
        guard tokens.indices.contains(index), case .number(let value, let ordinal, let digits) = tokens[index] else {
            return nil
        }
        return (value, ordinal, digits)
    }

    private func dayNumber(at index: Int) -> Int? {
        number(at: index).flatMap { (1...31).contains($0.value) ? $0.value : nil }
    }

    /// How many, for the words that end at `index`: "two", "a", "an", "a couple of". `start` is where they begin.
    private func amount(endingAt index: Int) -> (value: Int, start: Int)? {
        if let value = number(at: index), !value.ordinal { return (value.value, index) }
        if word(at: index) == "a" || word(at: index) == "an" { return (1, index) }
        let couple = word(at: index) == "couple" ? index : word(at: index) == "of" && word(at: index - 1) == "couple" ? index - 1 : nil
        guard let couple else { return nil }
        return (2, word(at: couple - 1) == "a" ? couple - 1 : couple)
    }

    private func has(_ word: String) -> Bool {
        tokens.contains(.word(word))
    }

    private func has(sequence words: [String]) -> Bool {
        guard tokens.count >= words.count else { return false }
        return (0...(tokens.count - words.count)).contains { start in
            words.indices.allSatisfy { word(at: start + $0) == words[$0] }
        }
    }

    /// "May" is also an everyday verb. It is a month next to a day number, after a word that leads into a date, or alone.
    private func mayIsAMonth(at index: Int) -> Bool {
        if tokens.count == 1 || dayNumber(at: index + 1) != nil || dayNumber(at: index - 1) != nil { return true }
        guard let before = word(at: index - 1) else { return false }
        return ["in", "by", "of", "until", "till", "before", "during", "next", "this", "early", "late", "mid", "since"]
            .contains(before)
    }

    // MARK: Calendar arithmetic

    private func adding(days: Int, to date: Date) -> Date? {
        calendar.date(byAdding: .day, value: days, to: date)
    }

    /// The date with exactly these parts, or nil when there is no such day (30 February).
    private func date(year: Int, month: Int, day: Int) -> Date? {
        let parts = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: parts),
              calendar.dateComponents([.year, .month, .day], from: date) == parts else { return nil }
        return date
    }

    /// The next day that falls on `weekday` (1 is Sunday), after today unless `countingToday`.
    private func next(weekday: Int, countingToday: Bool = false) -> Date? {
        let ahead = (weekday - calendar.component(.weekday, from: today) + 7) % 7
        return adding(days: ahead == 0 && !countingToday ? 7 : ahead, to: today)
    }

    /// The calendar week `offset` weeks after this one.
    private func week(offsetBy offset: Int) -> DateInterval? {
        adding(days: offset * 7, to: today).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
    }

    private func day(_ weekday: Int, in week: DateInterval) -> Date? {
        let ahead = (weekday - calendar.component(.weekday, from: week.start) + 7) % 7
        return adding(days: ahead, to: week.start)
    }

    /// The last day of the stretch of `months` that begins on `first`.
    private func lastDay(from first: Date, months: Int) -> Date? {
        calendar.date(byAdding: .month, value: months, to: first).flatMap { adding(days: -1, to: $0) }
    }

    /// A day in the stretch of `months` that begins on `first`: where the words point, or by the role when
    /// they do not say. Work in a stretch that is already under way starts today, not back on its first day.
    ///
    /// A start or a middle that has already gone by is never the answer. With `rolls` it is the next
    /// stretch's instead, and without there is none.
    private func place(in first: Date, months: Int, position: Position?, rolls: Bool) -> Date? {
        guard let last = lastDay(from: first, months: months) else { return nil }
        switch position {
        case .start, .middle:
            let days = calendar.dateComponents([.day], from: first, to: last).day ?? 0
            guard let chosen = position == .start ? first : adding(days: days / 2, to: first) else { return nil }
            if chosen >= today { return chosen }
            guard rolls, let following = calendar.date(byAdding: .month, value: months, to: first) else { return nil }
            return place(in: following, months: months, position: position, rolls: false)
        case .end:
            return last
        case nil:
            return role == .due ? last : max(first, today)
        }
    }

    // MARK: Vocabulary

    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5,
        "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9,
        "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]

    /// By `Calendar`'s numbering, where Sunday is 1.
    private static let weekdays: [String: Int] = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
    ]

    /// A length of time, as so many of a calendar unit.
    private static let units: [String: (component: Calendar.Component, count: Int)] = [
        "minute": (.minute, 1), "minutes": (.minute, 1), "hour": (.hour, 1), "hours": (.hour, 1),
        "day": (.day, 1), "days": (.day, 1), "week": (.day, 7), "weeks": (.day, 7),
        "fortnight": (.day, 14), "fortnights": (.day, 14),
        "month": (.month, 1), "months": (.month, 1), "year": (.year, 1), "years": (.year, 1),
    ]

    /// Words that count forwards or backwards from another day.
    private static let directions: [String: Int] = ["from": 1, "after": 1, "before": -1]

    /// Words that make a length of time into a day: "in two weeks", "within the next ten days".
    private static let leadIns: Set<String> = ["in", "within", "next", "coming", "following"]

    /// Words that lead into a day of the month written in digits: "on 15th", "by 20th".
    private static let beforeADay: Set<String> = ["on", "by", "before", "until", "till", "from", "since", "around"]

    /// Words that can follow a day of the month. Anything else after an ordinal means it is counting
    /// something other than days: "the second draft", "the first one".
    private static let afterADay: Set<String> = [
        "at", "by", "or", "and", "so", "to", "through", "until", "for", "on", "if", "when", "because",
        "then", "latest", "please", "morning", "afternoon", "evening", "night", "onwards", "onward",
    ]
}
