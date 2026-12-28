import Foundation
import Synchronization
import Testing
@testable import GotIt

/// Sending one task, against a stand-in for the task manager's server.
@Suite(.timeLimit(.minutes(1)))
struct TaskSenderTests {
    private let server = FakeServer()
    private var sender: ServerTaskSender { ServerTaskSender(connector: server) }
    private let mindwtr = TaskManagerConnection(kind: .mindwtr, address: try! ServerAddress("https://tasks.example.com/mcp"))
    private let other = TaskManagerConnection(
        kind: .other, address: try! ServerAddress("https://issues.example.com/mcp"),
        mapping: ToolMapping(tool: "create_issue", title: "title")
    )
    private let task = OutgoingTask(title: "Send the report to Dana", due: .init(year: 2027, month: 1, day: 8), key: "key-1")

    @Test func sendsTheTaskAndReportsWhatTheServerCalledIt() async {
        let result = await sender.send(task, to: mindwtr, token: "secret-token", unansweredSince: nil)
        #expect(result == .sent(remoteID: "task-1"))
        #expect(server.added.map(\.arguments) == [["title": .string("Send the report to Dana"), "dueDate": .string("2027-01-08")]])
        #expect(server.connections == [.init(address: "https://tasks.example.com/mcp", token: "secret-token")])
        #expect(server.openSessions == 0)
    }

    @Test func aRefusedTokenSendsNothing() async {
        server.failConnecting(with: .unauthorized)
        #expect(await sender.send(task, to: mindwtr, token: "old", unansweredSince: nil) == .blocked(.unauthorized))
        #expect(server.calls.isEmpty)
    }

    @Test func aServerThatCannotBeReachedIsTriedLater() async {
        server.failConnecting(with: .unreachable("The Internet connection appears to be offline."))
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil)
            == .later("The Internet connection appears to be offline.", retryAfter: nil))

        server.failConnecting(with: .busy(retryAfter: 60))
        guard case .later(_, retryAfter: 60) = await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil) else {
            Issue.record("A busy server says when to come back")
            return
        }
    }

    @Test func aConnectionThatDropsBeforeTheTaskGoesOutLeavesNoDoubt() async {
        // Listing the tools changes nothing on the server, so nothing can have been added.
        server.failListing(with: .noAnswer("The network connection was lost."))
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil)
            == .later("The network connection was lost.", retryAfter: nil))
        #expect(server.added.isEmpty)
        #expect(server.openSessions == 0)
    }

    @Test func aServerThatIsNotTheTaskManagerStopsEverything() async {
        server.tools = [RemoteTool(name: "something_else")]
        guard case .blocked(.setup(let why)) = await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil) else {
            Issue.record("Expected to be stopped")
            return
        }
        #expect(why.contains("mindwtr_add_task"))
        #expect(server.added.isEmpty)
    }

    @Test func aTaskTheServerWillNotTakeIsRejectedWithItsReason() async {
        server.answerAdding(with: ToolReply(texts: ["MCP error -32602: Input validation error: title too long"], isError: true))
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil)
            == .rejected("MCP error -32602: Input validation error: title too long"))
    }

    @Test func aReadOnlyServerStopsEverythingRatherThanBlamingTheTask() async {
        server.answerAdding(with: ToolReply(texts: [#"{"error": "Database opened read-only.", "code": "read_only"}"#], isError: true))
        guard case .blocked(.setup) = await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil) else {
            Issue.record("Expected to be stopped")
            return
        }
    }

    // MARK: No answer

    @Test func noAnswerFromAServerThatCanBeAskedIsCheckedNextTime() async {
        server.failAdding(with: .noAnswer("The request timed out."))
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: nil) == .unanswered("The request timed out."))
    }

    @Test func aTaskThatArrivedAfterAllIsNotSentAgain() async {
        let since = Date.now
        server.listed = [[
            "id": .string("task-9"), "title": .string("Send the report to Dana"), "dueDate": .string("2027-01-08"),
            "createdAt": .string(since.addingTimeInterval(1).formatted(.iso8601)),
        ]]
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: since) == .sent(remoteID: "task-9"))
        #expect(server.added.isEmpty)
        #expect(server.calls.map(\.tool) == ["mindwtr_list_tasks"])
    }

    @Test func aTaskThatNeverArrivedIsSentAgain() async {
        server.listed = [["id": .string("x"), "title": .string("Something else"), "createdAt": .string(Date.now.formatted(.iso8601))]]
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: .now) == .sent(remoteID: "task-1"))
        #expect(server.calls.map(\.tool) == ["mindwtr_list_tasks", "mindwtr_add_task"])
    }

    @Test func whenTheServerCannotBeAskedRightNowNothingIsSentBlind() async {
        server.failListingTasks(with: .unreachable("offline"))
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: .now) == .later("offline", retryAfter: nil))
        #expect(server.added.isEmpty)
    }

    @Test func aServerThatRemembersRepeatsIsSimplySentTheTaskAgain() async {
        server.tools = [FakeServer.mindwtrAdd(extra: ["idempotencyKey"]), RemoteTool(name: "mindwtr_list_tasks")]
        #expect(await sender.send(task, to: mindwtr, token: nil, unansweredSince: .now) == .sent(remoteID: "task-1"))
        #expect(server.calls.map(\.tool) == ["mindwtr_add_task"])
        #expect(server.added.first?.arguments["idempotencyKey"] == .string("key-1"))
    }

    @Test func aServerThatCannotBeAskedLeavesItToThePerson() async {
        server.tools = [RemoteTool(name: "create_issue", inputSchema: .object(["properties": .object(["title": .object([:])])]))]
        server.failAdding(with: .noAnswer("The request timed out."))
        #expect(await sender.send(task, to: other, token: nil, unansweredSince: nil) == .unconfirmed("The request timed out."))

        // And it is never sent a second time on its own.
        server.failAdding(with: nil)
        guard case .unconfirmed = await sender.send(task, to: other, token: nil, unansweredSince: .now) else {
            Issue.record("Expected to wait for the person")
            return
        }
        #expect(server.added.count == 1)
    }

    @Test func aConnectionWithNoToolChosenSendsNothing() async {
        var unfinished = other
        unfinished.mapping = nil
        guard case .blocked(.setup) = await sender.send(task, to: unfinished, token: nil, unansweredSince: nil) else {
            Issue.record("Expected to be stopped")
            return
        }
        #expect(server.connections.isEmpty)
    }
}

/// Stands in for a task manager's server. It answers as Mindwtr's does unless told otherwise.
nonisolated final class FakeServer: TaskManagerConnector {
    struct Connection: Equatable {
        var address: String
        var token: String?
    }

    private struct State {
        var tools = [FakeServer.mindwtrAdd(), RemoteTool(name: "mindwtr_list_tasks")]
        var connections: [Connection] = []
        var calls: [ToolCall] = []
        var openSessions = 0
        var listed: [[String: JSONValue]] = []
        var connectFailure: ServerFailure?
        var listFailure: ServerFailure?
        var listTasksFailure: ServerFailure?
        var addFailure: ServerFailure?
        var addReply: ToolReply?
    }

    private let state = Mutex(State())

    static func mindwtrAdd(extra: [String] = []) -> RemoteTool {
        let names = ["title", "description", "dueDate", "startTime", "assignedTo"] + extra
        return RemoteTool(name: "mindwtr_add_task", inputSchema: .object([
            "properties": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, .object([:])) })),
        ]))
    }

    var tools: [RemoteTool] {
        get { state.withLock { $0.tools } }
        set { state.withLock { $0.tools = newValue } }
    }

    /// What the server says it was given lately.
    var listed: [[String: JSONValue]] {
        get { state.withLock { $0.listed } }
        set { state.withLock { $0.listed = newValue } }
    }

    var connections: [Connection] { state.withLock { $0.connections } }
    var calls: [ToolCall] { state.withLock { $0.calls } }
    var added: [ToolCall] { calls.filter { $0.tool != "mindwtr_list_tasks" } }
    var openSessions: Int { state.withLock { $0.openSessions } }

    func failConnecting(with failure: ServerFailure?) { state.withLock { $0.connectFailure = failure } }
    func failListing(with failure: ServerFailure?) { state.withLock { $0.listFailure = failure } }
    func failListingTasks(with failure: ServerFailure?) { state.withLock { $0.listTasksFailure = failure } }
    func failAdding(with failure: ServerFailure?) { state.withLock { $0.addFailure = failure } }
    func answerAdding(with reply: ToolReply?) { state.withLock { $0.addReply = reply } }

    func connect(to address: ServerAddress, token: String?) async throws(ServerFailure) -> any TaskManagerSession {
        let failure = state.withLock { state in
            state.connections.append(Connection(address: address.url.absoluteString, token: token))
            if state.connectFailure == nil { state.openSessions += 1 }
            return state.connectFailure
        }
        if let failure { throw failure }
        return Session(server: self)
    }

    private struct Session: TaskManagerSession {
        let server: FakeServer
        let serverName: String? = "fake 1.0"

        func tools() async throws(ServerFailure) -> [RemoteTool] {
            let (failure, tools) = server.state.withLock { ($0.listFailure, $0.tools) }
            if let failure { throw failure }
            return tools
        }

        func call(_ call: ToolCall) async throws(ServerFailure) -> ToolReply {
            let outcome: Result<ToolReply, ServerFailure> = server.state.withLock { state in
                state.calls.append(call)
                if call.tool == "mindwtr_list_tasks" {
                    if let failure = state.listTasksFailure { return .failure(failure) }
                    return .success(ToolReply(structured: .object(["tasks": .array(state.listed.map(JSONValue.object))])))
                }
                if let failure = state.addFailure { return .failure(failure) }
                let number = state.calls.count { $0.tool != "mindwtr_list_tasks" }
                return .success(state.addReply ?? ToolReply(texts: [#"{"task": {"id": "task-\#(number)"}}"#]))
            }
            return try outcome.get()
        }

        func close() async {
            server.state.withLock { $0.openSessions -= 1 }
        }
    }
}
