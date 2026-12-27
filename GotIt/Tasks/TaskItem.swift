import Foundation
import SwiftData

/// Something to do: picked out of a transcript by the language model, or typed in by hand.
@Model
final class TaskItem {
    var title: String
    /// Who it is for. Empty when nobody was named, and `Assignee.me` when the speaker took it on.
    var assignee: String
    /// The day work begins, at the start of that day.
    var startDate: Date?
    /// The day it has to be finished, at the start of that day.
    var dueDate: Date?
    var isDone: Bool
    /// When it was added to the list.
    var createdAt: Date
    /// When the words it came from were said, for a task found in a transcript.
    /// That can be long before it was added, if the transcript was read later.
    var spokenAt: Date?
    /// The words it came from, for a task found in a transcript.
    var quote: String
    /// The file name of the transcript it came from.
    var transcriptName: String?

    init(
        title: String,
        assignee: String = "",
        startDate: Date? = nil,
        dueDate: Date? = nil,
        isDone: Bool = false,
        createdAt: Date = .now,
        spokenAt: Date? = nil,
        quote: String = "",
        transcriptName: String? = nil
    ) {
        self.title = title
        self.assignee = assignee
        self.startDate = startDate
        self.dueDate = dueDate
        self.isDone = isDone
        self.createdAt = createdAt
        self.spokenAt = spokenAt
        self.quote = quote
        self.transcriptName = transcriptName
    }

    /// Where it belongs in the order things came up: when it was said, or when it was typed in.
    var arose: Date { spokenAt ?? createdAt }
}
