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
