import Foundation

/// A task as it leaves the device: what the person reviewed, and nothing else.
///
/// It is made once, from the task as it stood when it was reviewed, and everything that sends it
/// works from this copy. Nothing rewrites it on the way out.
nonisolated struct OutgoingTask: Hashable, Sendable {
    var title: String
    /// Who it is for, when that is someone other than the person using the app.
    var assignee: String?
    var start: Day?
    var due: Day?
    /// The words it came from and when they were said, when those are being sent along.
    var notes: String?
    /// The same for every attempt to send this task.
    var key: String

    /// A day on the calendar, with no time of day and no time zone to get wrong on the way.
    struct Day: Hashable, Sendable {
        var year: Int
        var month: Int
        var day: Int

        /// As `2027-01-31`.
        var iso: String {
            String(format: "%04d-%02d-%02d", year, month, day)
        }

        init(year: Int, month: Int, day: Int) {
            (self.year, self.month, self.day) = (year, month, day)
        }

        init(_ date: Date, calendar: Calendar) {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        }

        /// The first moment of the day as `2027-01-31T00:00:00-07:00`, for a server that wants a time too.
        func startOfDay(in calendar: Calendar) -> String {
            let midnight = calendar.date(from: DateComponents(year: year, month: month, day: day))
            let seconds = midnight.map { calendar.timeZone.secondsFromGMT(for: $0) } ?? 0
            let offset = seconds == 0
                ? "Z"
                : String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) / 60 % 60)
            return "\(iso)T00:00:00\(offset)"
        }
    }
}

extension OutgoingTask {
    /// - Parameter includesQuote: Whether the words the task came from go with it. They are part of
    ///   the transcript, so sending them is a choice the person makes when connecting a task manager.
    init(_ task: TaskItem, key: String, includesQuote: Bool, calendar: Calendar = .current, locale: Locale = .current) {
        let assignee = task.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            title: task.title.trimmingCharacters(in: .whitespacesAndNewlines),
            assignee: assignee.isEmpty || assignee.caseInsensitiveCompare(Assignee.me) == .orderedSame ? nil : assignee,
            start: task.startDate.map { Day($0, calendar: calendar) },
            due: task.dueDate.map { Day($0, calendar: calendar) },
            notes: includesQuote
                ? Self.notes(quote: task.quote, heard: task.spokenAt, calendar: calendar, locale: locale) : nil,
            key: key
        )
    }

    /// What was said and when, for the task manager's notes. Nil when the task was typed in by hand.
    static func notes(quote: String, heard: Date?, calendar: Calendar, locale: Locale) -> String? {
        let quote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return nil }
        guard let heard else { return "“\(quote)”" }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        return "“\(quote)”\nHeard \(heard.formatted(style))."
    }
}
