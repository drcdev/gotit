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

    /// When the person using the app said it is right. Only a reviewed task is ever sent anywhere.
    var reviewedAt: Date?
    /// When the task manager confirmed it had the task.
    var sentAt: Date?
    /// The name of the task manager it was sent to.
    var sentTo: String?
    /// What the task manager calls it, if it said.
    var remoteID: String?
    /// The same for every attempt to send this task, so that a task manager which understands it can tell a repeat.
    var sendKey: String?
    /// When it was first sent without an answer coming back. Until that is cleared up, the task may or may not
    /// have arrived, and it is not sent again without checking.
    var sendStartedAt: Date?
    /// Why the task manager would not take it, when the fault is with this task and not the connection.
    var sendProblem: String?

    init(
        title: String,
        assignee: String = "",
        startDate: Date? = nil,
        dueDate: Date? = nil,
        isDone: Bool = false,
        createdAt: Date = .now,
        spokenAt: Date? = nil,
        quote: String = "",
        transcriptName: String? = nil,
        reviewedAt: Date? = nil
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
        self.reviewedAt = reviewedAt
    }

    /// Where it belongs in the order things came up: when it was said, or when it was typed in.
    var arose: Date { spokenAt ?? createdAt }

    /// How far it has got on its way to the task manager.
    enum Stage: Equatable {
        /// Nobody has said it is right yet. It stays on this device.
        case toReview
        /// Reviewed, and not yet known to have arrived.
        case reviewed
        case sent
    }

    var stage: Stage {
        if sentAt != nil { return .sent }
        return reviewedAt == nil ? .toReview : .reviewed
    }

    /// Whether it is waiting to be sent: reviewed, still to do, and not yet known to have arrived.
    var isWaitingToSend: Bool {
        stage == .reviewed && !isDone
    }
}
