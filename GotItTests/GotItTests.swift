import Foundation
import SwiftData
import Testing
@testable import GotIt

struct TaskStoreTests {
    @Test func aTaskRoundTripsThroughTheStore() throws {
        let store = TaskStore.open(inMemoryOnly: true)
        #expect(store.problem == nil)
        let context = ModelContext(store.container)

        let due = Date(timeIntervalSince1970: 1_000_000)
        context.insert(TaskItem(title: "Send the report", assignee: "Dana", dueDate: due, quote: "Dana, send the report."))
        try context.save()

        let tasks = try ModelContext(store.container).fetch(FetchDescriptor<TaskItem>())
        #expect(tasks.map(\.title) == ["Send the report"])
        #expect(tasks.first?.assignee == "Dana")
        #expect(tasks.first?.dueDate == due)
        #expect(tasks.first?.startDate == nil)
        #expect(tasks.first?.isDone == false)
    }
}

/// The task list as builds before sending existed kept it.
private enum BeforeSending {
    @Model
    final class TaskItem {
        var title: String
        var assignee: String
        var startDate: Date?
        var dueDate: Date?
        var isDone: Bool
        var createdAt: Date
        var spokenAt: Date?
        var quote: String
        var transcriptName: String?

        init(title: String, assignee: String, dueDate: Date?, isDone: Bool, createdAt: Date, quote: String, transcriptName: String?) {
            self.title = title
            self.assignee = assignee
            self.dueDate = dueDate
            self.isDone = isDone
            self.createdAt = createdAt
            self.quote = quote
            self.transcriptName = transcriptName
        }
    }

    @Model
    final class ExtractionProgress {
        @Attribute(.unique) var transcriptName: String
        var checkedBytes: Int
        var marks: [TimeMark]
        var skippedPassages: Int

        init(transcriptName: String, checkedBytes: Int) {
            self.transcriptName = transcriptName
            self.checkedBytes = checkedBytes
            self.marks = []
            self.skippedPassages = 0
        }
    }
}

struct TaskStoreUpgradeTests {
    /// A list saved by an earlier build opens in this one with every task still there, none of them
    /// reviewed and none of them sent, and the place each transcript had been read up to unchanged.
    @Test func aListSavedBeforeSendingExistedIsKept() throws {
        let folder = URL.temporaryDirectory.appending(path: "upgrade-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Tasks.store")
        let due = Date(timeIntervalSince1970: 1_800_000_000)

        do {
            let before = Schema([BeforeSending.TaskItem.self, BeforeSending.ExtractionProgress.self])
            let container = try ModelContainer(for: before, configurations: ModelConfiguration(schema: before, url: file))
            let context = ModelContext(container)
            context.insert(BeforeSending.TaskItem(
                title: "Send the report", assignee: "Dana", dueDate: due, isDone: false, createdAt: .now,
                quote: "Dana, send the report.", transcriptName: "meeting.txt"
            ))
            context.insert(BeforeSending.TaskItem(
                title: "Book the room", assignee: "Me", dueDate: nil, isDone: true, createdAt: .now, quote: "", transcriptName: nil
            ))
            context.insert(BeforeSending.ExtractionProgress(transcriptName: "meeting.txt", checkedBytes: 1234))
            try context.save()
        }

        let now = Schema([TaskItem.self, ExtractionProgress.self])
        let container = try ModelContainer(for: now, configurations: ModelConfiguration(schema: now, url: file))
        let context = ModelContext(container)
        let tasks = try context.fetch(FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.title)]))
        #expect(tasks.map(\.title) == ["Book the room", "Send the report"])
        #expect(tasks.map(\.isDone) == [true, false])
        #expect(tasks.last?.assignee == "Dana")
        #expect(tasks.last?.dueDate == due)
        #expect(tasks.last?.quote == "Dana, send the report.")
        #expect(tasks.last?.transcriptName == "meeting.txt")
        // Nothing saved before this build has been reviewed, so nothing saved before it is sent anywhere.
        #expect(tasks.allSatisfy { $0.stage == .toReview && !$0.isWaitingToSend })
        #expect(tasks.allSatisfy { $0.sentAt == nil && $0.sendStartedAt == nil && $0.sendKey == nil && $0.sendProblem == nil })
        #expect(try context.fetch(FetchDescriptor<ExtractionProgress>()).map(\.checkedBytes) == [1234])

        // And it can be written to in its new shape.
        tasks.last?.reviewedAt = .now
        try context.save()
        #expect(try ModelContext(container).fetch(FetchDescriptor<TaskItem>()).count { $0.stage == .reviewed } == 1)
    }
}
