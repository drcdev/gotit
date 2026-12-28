import Foundation
import SwiftData
import Synchronization
import Testing
@testable import GotIt

/// Which tasks are sent, when, and what is remembered about each, with a stand-in for the sending itself.
@Suite(.timeLimit(.minutes(1)))
struct TaskSendingCoordinatorTests {
    private let store = TaskStore.open(inMemoryOnly: true)
    private let sender = FakeSender()
    private let secrets = TemporarySecretStore()
    private let settings: TaskManagerSettings
    private let defaults: UserDefaults
    /// A coordinator stops when nothing holds on to it, so the test holds on to the ones it makes.
    private let kept = Kept()

    private var context: ModelContext { store.container.mainContext }

    init() throws {
        let suite = "dev.drc.gotit.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(
            TaskManagerConnection(kind: .mindwtr, address: try ServerAddress("https://tasks.example.com/mcp")),
            token: "secret-token"
        )
    }

    /// Timings short enough for a test.
    private var timing: TaskSendingCoordinator.Timing {
        TaskSendingCoordinator.Timing(firstRetry: 0.01, longestRetry: 0.02, recheck: 0.01)
    }

    @discardableResult
    private func start(_ timing: TaskSendingCoordinator.Timing? = nil) -> TaskSendingCoordinator {
        let coordinator = TaskSendingCoordinator(
            settings: settings, container: store.container, sender: sender, timing: timing ?? self.timing
        )
        kept.coordinators.append(coordinator)
        coordinator.start()
        return coordinator
    }

    @discardableResult
    private func add(_ title: String, reviewed: Date? = .now, quote: String = "") throws -> TaskItem {
        let task = TaskItem(title: title, spokenAt: quote.isEmpty ? nil : .now, quote: quote, reviewedAt: reviewed)
        context.insert(task)
        try context.save()
        return task
    }

    /// The task list as someone else looking at the store sees it: only what has been saved.
    private func saved(_ title: String) throws -> TaskItem {
        let tasks = try ModelContext(store.container).fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.title == title }))
        return try #require(tasks.first)
    }

    /// Long enough for anything that was going to be sent to have been.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(80))
    }

    // MARK: What is sent

    @Test func sendsATaskOnceItIsReviewedAndNotBefore() async throws {
        let task = try add("Send the report", reviewed: nil)
        let coordinator = start()
        try await settle()
        #expect(sender.sends.isEmpty)

        task.reviewedAt = .now
        try context.save()
        coordinator.tasksChanged()
        try await eventually { task.sentAt != nil }

        #expect(sender.sends.map(\.task.title) == ["Send the report"])
        #expect(sender.sends.first?.token == "secret-token")
        #expect(sender.sends.first?.connection.address.host == "tasks.example.com")
        #expect(sender.sends.first?.unansweredSince == nil)
        let recorded = try saved("Send the report")
        #expect(recorded.sentAt != nil)
        #expect(recorded.sentTo == "Mindwtr")
        #expect(recorded.remoteID == "remote-1")
        #expect(recorded.sendStartedAt == nil)
        #expect(recorded.stage == .sent)
        try await eventually { coordinator.status == .idle }
    }

    @Test func aTaskIsSentOnce() async throws {
        let task = try add("Send the report")
        let coordinator = start()
        try await eventually { task.sentAt != nil }
        coordinator.tasksChanged()
        coordinator.appBecameActive()
        coordinator.retry()
        try await settle()
        #expect(sender.sends.count == 1)
    }

    @Test func aTaskTickedOffBeforeItWentIsNotSent() async throws {
        let task = try add("Send the report")
        task.isDone = true
        try context.save()
        start()
        try await settle()
        #expect(sender.sends.isEmpty)
    }

    @Test func nothingIsSentUntilATaskManagerIsConnected() async throws {
        try settings.disconnect()
        let task = try add("Send the report")
        let coordinator = start()
        try await settle()
        #expect(sender.sends.isEmpty)
        #expect(coordinator.status == .idle)

        try settings.connect(
            TaskManagerConnection(kind: .mindwtr, address: try ServerAddress("https://tasks.example.com/mcp")), token: "t"
        )
        try await eventually { task.sentAt != nil }
    }

    @Test func sendsInTheOrderTasksWereReviewed() async throws {
        try add("Second", reviewed: .now)
        try add("First", reviewed: .now - 60)
        try add("Third", reviewed: .now + 60)
        start()
        try await eventually { sender.sends.count == 3 }
        #expect(sender.sends.map(\.task.title) == ["First", "Second", "Third"])
    }

    @Test func whatWasSaidGoesOnlyWhenThePersonChoseThat() async throws {
        try add("With the words", quote: "Remind me to send the report.")
        start()
        try await eventually { sender.sends.count == 1 }
        #expect(sender.sends[0].task.notes?.contains("Remind me to send the report.") == true)

        settings.setIncludesQuote(false)
        try add("Without them", quote: "Remind me to call the venue.")
        try await eventually { sender.sends.count == 2 }
        #expect(sender.sends[1].task.notes == nil)
    }

    @Test func waitsToBeToldWhenSetNotToSendByItself() async throws {
        settings.setSendsWhenReviewed(false)
        let first = try add("First")
        let coordinator = start()
        try await settle()
        #expect(sender.sends.isEmpty)

        coordinator.sendNow()
        try await eventually { first.sentAt != nil }

        // The next one waits to be told again.
        let second = try add("Second")
        coordinator.tasksChanged()
        try await settle()
        #expect(second.sentAt == nil)
        #expect(sender.sends.count == 1)
    }

    // MARK: Nothing lost, nothing twice

    @Test func savesThatATaskIsOnItsWayBeforeItGoes() async throws {
        let task = try add("Send the report")
        sender.hold()
        let coordinator = start()
        try await eventually { sender.sends.count == 1 }

        // If the app were closed now, the list would say this task is in doubt.
        let recorded = try saved("Send the report")
        #expect(recorded.sendStartedAt != nil)
        #expect(recorded.sendKey == sender.sends[0].task.key)
        #expect(recorded.sentAt == nil)
        #expect(coordinator.status == .sending)
        #expect(coordinator.sendingID == task.persistentModelID)

        sender.release()
        try await eventually { task.sentAt != nil }
        #expect(coordinator.sendingID == nil)
    }

    @Test func aTaskLeftInDoubtByAnEarlierRunIsLookedForBeforeItIsSentAgain() async throws {
        let began = Date.now - 3600
        let task = try add("Send the report")
        task.sendStartedAt = began
        task.sendKey = "key-from-before"
        try context.save()

        start()
        try await eventually { task.sentAt != nil }
        #expect(sender.sends.count == 1)
        #expect(sender.sends[0].unansweredSince == began)
        #expect(sender.sends[0].task.key == "key-from-before")
    }

    @Test func noAnswerKeepsTheTaskInDoubtUntilItIsSettled() async throws {
        let task = try add("Send the report")
        sender.answer(.unanswered("The request timed out."), .sent(remoteID: "found-it"))
        start()
        try await eventually { task.sentAt != nil }

        #expect(sender.sends.count == 2)
        #expect(sender.sends[0].unansweredSince == nil)
        // The second time, the sender is told when the first went, so that it asks before sending.
        #expect(sender.sends[1].unansweredSince != nil)
        #expect(sender.sends[1].task.key == sender.sends[0].task.key)
        #expect(task.remoteID == "found-it")
        #expect(task.sendStartedAt == nil)
    }

    @Test func triesAgainWhenTheServerCannotBeReached() async throws {
        let task = try add("Send the report")
        sender.answer(.later("offline", retryAfter: nil), .later("offline", retryAfter: nil), .sent(remoteID: "r"))
        let coordinator = start()
        try await eventually { task.sentAt != nil }
        #expect(sender.sends.count == 3)
        // Nothing went out, so there is nothing to be in doubt about.
        #expect(sender.sends.allSatisfy { $0.unansweredSince == nil })
        try await eventually { coordinator.status == .idle }
    }

    @Test func saysWhyItIsWaitingAndCanBeToldToTryNow() async throws {
        let task = try add("Send the report")
        sender.answer(.later("The Internet connection appears to be offline.", retryAfter: nil), .sent(remoteID: "r"))
        let coordinator = start(TaskSendingCoordinator.Timing(firstRetry: 600, longestRetry: 900, recheck: 0.01))
        try await eventually { coordinator.status == .waiting("The Internet connection appears to be offline.") }
        try await settle()
        #expect(sender.sends.count == 1)
        #expect(try saved("Send the report").sendStartedAt == nil)

        coordinator.retry()
        try await eventually { task.sentAt != nil }
    }

    @Test func waitsAsLongAsABusyServerAsks() async throws {
        let task = try add("Send the report")
        sender.answer(.later("busy", retryAfter: 0.3), .sent(remoteID: "r"))
        start()
        try await eventually { sender.sends.count == 1 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(sender.sends.count == 1)
        try await eventually { task.sentAt != nil }
    }

    // MARK: Problems

    @Test func aTaskTheServerWillNotTakeIsSetAsideAndTheRestGoOn() async throws {
        let refused = try add("Too long", reviewed: .now - 60)
        let fine = try add("Fine")
        sender.answer(.rejected("The title is too long."))
        let coordinator = start()
        try await eventually { fine.sentAt != nil }

        #expect(refused.sentAt == nil)
        #expect(try saved("Too long").sendProblem == "The title is too long.")
        #expect(try saved("Too long").sendStartedAt == nil)
        try await settle()
        #expect(sender.sends.count == 2)

        // Changing the task clears the complaint, and it goes again.
        refused.title = "Shorter"
        refused.sendProblem = nil
        try context.save()
        coordinator.tasksChanged()
        try await eventually { refused.sentAt != nil }
        #expect(sender.sends.last?.task.title == "Shorter")
    }

    @Test func aRefusedTokenStopsEverythingUntilItIsPutRight() async throws {
        let task = try add("Send the report")
        try add("Another")
        sender.answer(.blocked(.unauthorized))
        let coordinator = start()
        try await eventually { coordinator.status == .stopped(.unauthorized) }

        // Asking again with the same token would only be turned away again.
        coordinator.tasksChanged()
        coordinator.appBecameActive()
        try await settle()
        #expect(sender.sends.count == 1)
        #expect(try saved("Send the report").sendStartedAt == nil)

        // Connecting again, with a new token, starts afresh.
        try settings.connect(
            TaskManagerConnection(kind: .mindwtr, address: try ServerAddress("https://tasks.example.com/mcp")), token: "new-token"
        )
        try await eventually { task.sentAt != nil }
        #expect(sender.sends.last?.token == "new-token")
    }

    @Test func aServerThatIsSetUpWrongIsTriedAgainWhenTheAppComesBack() async throws {
        let task = try add("Send the report")
        sender.answer(.blocked(.setup("The Mindwtr server is read-only.")))
        let coordinator = start()
        try await eventually { coordinator.status == .stopped(.setup("The Mindwtr server is read-only.")) }
        try await settle()
        #expect(sender.sends.count == 1)

        coordinator.appBecameActive()
        try await eventually { task.sentAt != nil }
    }

    @Test func whereTheServerCannotBeAskedThePersonDecides() async throws {
        let task = try add("Send the report")
        let other = try add("Another", reviewed: .now + 1)
        sender.answer(.unconfirmed("The request timed out."))
        let coordinator = start()
        try await eventually { other.sentAt != nil }

        // It is not sent again on its own, however many chances it gets.
        coordinator.tasksChanged()
        coordinator.appBecameActive()
        try await settle()
        #expect(sender.sends.count == 2)
        #expect(coordinator.isUndecided(task))
        #expect(try saved("Send the report").sendStartedAt != nil)
        #expect(task.sentAt == nil)

        coordinator.sendAgain(task)
        try await eventually { task.sentAt != nil }
        #expect(sender.sends.count == 3)
        // Sent afresh, as the person asked, without looking for it first.
        #expect(sender.sends[2].unansweredSince == nil)
        #expect(!coordinator.isUndecided(task))
    }

    @Test func thePersonCanSayThatATaskInDoubtArrived() async throws {
        let task = try add("Send the report")
        sender.answer(.unconfirmed("The request timed out."))
        let coordinator = start()
        try await eventually { coordinator.isUndecided(task) }

        coordinator.markSent(task)
        try await settle()
        #expect(sender.sends.count == 1)
        let recorded = try saved("Send the report")
        #expect(recorded.stage == .sent)
        #expect(recorded.sentTo == "Mindwtr")
        #expect(recorded.sendStartedAt == nil)
    }

    @Test func waitsForTheDeviceToBeUnlocked() async throws {
        let task = try add("Send the report")
        secrets.isLocked.withLock { $0 = true }
        let coordinator = start()
        try await eventually { coordinator.status == .stopped(.locked) }
        #expect(sender.sends.isEmpty)
        // Nothing was started, so nothing is in doubt.
        #expect(try saved("Send the report").sendStartedAt == nil)

        secrets.isLocked.withLock { $0 = false }
        coordinator.appBecameActive()
        try await eventually { task.sentAt != nil }
    }

    @Test func aTokenThatIsNotOnThisDeviceStopsEverythingAndSaysSo() async throws {
        try add("Send the report")
        try secrets.forget(named: "https://tasks.example.com")
        let coordinator = start()
        try await eventually {
            if case .stopped(.setup(let why)) = coordinator.status { why.contains("isn't on this device") } else { false }
        }
        #expect(sender.sends.isEmpty)
    }

    @Test func aTaskDeletedOnItsWayIsLeftAlone() async throws {
        let task = try add("Send the report")
        let other = try add("Another", reviewed: .now + 1)
        sender.hold()
        start()
        try await eventually { sender.sends.count == 1 }
        context.delete(task)
        try context.save()

        sender.release()
        try await eventually { other.sentAt != nil }
        #expect(sender.sends.count == 2)
    }

    @Test func takingBackAReviewKeepsATaskFromBeingSent() async throws {
        let first = try add("First")
        let second = try add("Second", reviewed: .now + 1)
        sender.hold()
        let coordinator = start()
        try await eventually { sender.sends.count == 1 }
        second.reviewedAt = nil
        try context.save()

        sender.release()
        try await eventually { first.sentAt != nil }
        coordinator.tasksChanged()
        try await settle()
        #expect(sender.sends.count == 1)
        #expect(second.stage == .toReview)
    }
}

private final class Kept {
    var coordinators: [TaskSendingCoordinator] = []
}

/// Stands in for sending. It says each task was sent, unless a test has lined up other answers.
private nonisolated final class FakeSender: TaskSender {
    struct Send {
        var task: OutgoingTask
        var connection: TaskManagerConnection
        var token: String?
        var unansweredSince: Date?
    }

    private struct State {
        var sends: [Send] = []
        var answers: [SendResult] = []
        var isHeld = false
    }

    private let state = Mutex(State())

    var sends: [Send] { state.withLock { $0.sends } }

    /// The answers to the next sends, in order. After them, every task is sent.
    func answer(_ answers: SendResult...) {
        state.withLock { $0.answers += answers }
    }

    /// Keeps every send from finishing until `release`.
    func hold() { state.withLock { $0.isHeld = true } }
    func release() { state.withLock { $0.isHeld = false } }

    func send(
        _ task: OutgoingTask, to connection: TaskManagerConnection, token: String?, unansweredSince: Date?
    ) async -> SendResult {
        let (number, answer) = state.withLock { state in
            state.sends.append(Send(task: task, connection: connection, token: token, unansweredSince: unansweredSince))
            return (state.sends.count, state.answers.isEmpty ? nil : state.answers.removeFirst())
        }
        while state.withLock({ $0.isHeld }) {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return answer ?? .sent(remoteID: "remote-\(number)")
    }
}
