import Foundation
import Testing
@testable import GotIt

/// Not a test of the app alone but of the app against a real task manager server, run on request:
///
///     TEST_RUNNER_GOTIT_MCP_URL=https://localhost:8743/mcp TEST_RUNNER_GOTIT_MCP_TOKEN=<token> \
///       xcodebuild test ... -only-testing:GotItTests/LiveTaskManagerTests
///
/// It goes through everything the app does to send a task: the real connection, encrypted, with the
/// real protocol library, to a real Mindwtr server. It adds tasks to whatever that server keeps, so
/// point it at one with a database made for the purpose. See docs/task-manager-mcp.md.
@Suite(.enabled(if: LiveServer.address != nil), .timeLimit(.minutes(2)))
struct LiveTaskManagerTests {
    private let sender = ServerTaskSender(connector: MCPConnector())

    private func task(_ name: String) -> OutgoingTask {
        OutgoingTask(
            title: "GotIt live test: \(name) \(UUID().uuidString.prefix(8))",
            assignee: "Dana",
            start: .init(year: 2027, month: 1, day: 4),
            due: .init(year: 2027, month: 1, day: 8),
            notes: "“Dana, please send the report by Friday.”\nHeard 27 Dec 2026 at 14:05.",
            key: UUID().uuidString
        )
    }

    @Test func aTaskReachesMindwtrAndIsNotAddedTwice() async throws {
        let address = try #require(LiveServer.address)
        let connection = TaskManagerConnection(kind: .mindwtr, address: address)
        let task = task("once")
        let began = Date.now

        let clock = ContinuousClock()
        let started = clock.now
        let first = await sender.send(task, to: connection, token: LiveServer.token, unansweredSince: nil)
        print("MEASURE live send: \(first) in \(clock.now - started)")
        guard case .sent(let remoteID?) = first else {
            Issue.record("The task was not sent: \(first)")
            return
        }

        // As if the answer to that had never arrived: the server is asked, and the task is found, not added again.
        let second = await sender.send(task, to: connection, token: LiveServer.token, unansweredSince: began)
        #expect(second == .sent(remoteID: remoteID))

        let session = try await MCPConnector().connect(to: address, token: LiveServer.token)
        print("MEASURE live server: \(session.serverName ?? "unnamed")")
        let tools = try await session.tools()
        let listed = try await session.call(try #require(MindwtrProfile().recentCall(tools: tools)))
        await session.close()
        let copies = try #require(listed.json?["tasks"]?.array).filter { $0["title"]?.string == task.title }
        #expect(copies.count == 1)
        #expect(copies.first?["status"]?.string == "inbox")
        #expect(copies.first?["assignedTo"]?.string == "Dana")
        #expect(copies.first?["startTime"]?.string == "2027-01-04")
        #expect(copies.first?["dueDate"]?.string == "2027-01-08")
        #expect(copies.first?["description"]?.string == task.notes)
    }

    @Test func aWrongTokenIsTurnedAwayAndNothingIsSent() async throws {
        let address = try #require(LiveServer.address)
        let connection = TaskManagerConnection(kind: .mindwtr, address: address)
        let result = await sender.send(task("wrong token"), to: connection, token: "not-the-token-0123456789", unansweredSince: nil)
        #expect(result == .blocked(.unauthorized))
    }

    @Test func aTaskTheServerWillNotTakeIsRejectedWithItsReason() async throws {
        let address = try #require(LiveServer.address)
        let connection = TaskManagerConnection(kind: .mindwtr, address: address)
        var task = task("no title")
        task.title = ""
        let result = await sender.send(task, to: connection, token: LiveServer.token, unansweredSince: nil)
        guard case .rejected(let why) = result else {
            Issue.record("Expected a rejection, got \(result)")
            return
        }
        print("MEASURE live rejection: \(why)")
    }

    @Test func anAddressWithNoServerBehindItSaysSo() async throws {
        let address = try #require(LiveServer.address)
        let elsewhere = try ServerAddress(address.origin + "/not-here")
        let connection = TaskManagerConnection(kind: .mindwtr, address: elsewhere)
        let result = await sender.send(task("nowhere"), to: connection, token: LiveServer.token, unansweredSince: nil)
        guard case .blocked(.setup) = result else {
            Issue.record("Expected to be told the address is wrong, got \(result)")
            return
        }
    }
}

nonisolated enum LiveServer {
    static var address: ServerAddress? {
        ProcessInfo.processInfo.environment["GOTIT_MCP_URL"].flatMap { try? ServerAddress($0) }
    }

    static var token: String? {
        ProcessInfo.processInfo.environment["GOTIT_MCP_TOKEN"]
    }
}
