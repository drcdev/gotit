import Foundation
import Testing
@testable import GotIt

struct ServerAddressTests {
    @Test func onlyAnEncryptedAddressIsOne() throws {
        #expect(try ServerAddress("https://tasks.example.com/mcp").url.absoluteString == "https://tasks.example.com/mcp")
        #expect(try ServerAddress("  HTTPS://Tasks.Example.com:8443/mcp \n").origin == "https://tasks.example.com:8443")
        #expect(throws: ServerAddress.Problem.notEncrypted) { try ServerAddress("http://tasks.example.com/mcp") }
        // Not even for a server on this device or this network.
        #expect(throws: ServerAddress.Problem.notEncrypted) { try ServerAddress("http://127.0.0.1:8722/mcp") }
        #expect(throws: ServerAddress.Problem.notEncrypted) { try ServerAddress("ws://tasks.example.com/mcp") }
        #expect(throws: ServerAddress.Problem.notAnAddress) { try ServerAddress("tasks.example.com/mcp") }
        #expect(throws: ServerAddress.Problem.notAnAddress) { try ServerAddress("") }
        #expect(throws: ServerAddress.Problem.notAnAddress) { try ServerAddress("https:///mcp") }
    }

    @Test func aPasswordInTheAddressIsRefused() {
        #expect(throws: ServerAddress.Problem.hasCredentials) { try ServerAddress("https://don:secret@tasks.example.com/mcp") }
        #expect(throws: ServerAddress.Problem.hasCredentials) { try ServerAddress("https://token@tasks.example.com/mcp") }
    }

    @Test func theOriginIsWhatATokenBelongsTo() throws {
        let address = try ServerAddress("https://tasks.example.com/mcp?x=1#part")
        #expect(address.origin == "https://tasks.example.com")
        #expect(address.url.fragment == nil)
        #expect(try ServerAddress("https://tasks.example.com/other").origin == address.origin)
        #expect(try ServerAddress("https://tasks.example.com:444/mcp").origin != address.origin)
        #expect(try ServerAddress("https://evil.example.com/mcp").origin != address.origin)
    }

    @Test func itSurvivesBeingSaved() throws {
        let address = try ServerAddress("https://tasks.example.com/mcp")
        let saved = try JSONEncoder().encode([address])
        #expect(try JSONDecoder().decode([ServerAddress].self, from: saved) == [address])
        // An address that was changed to an unencrypted one where it is saved is not read back at all.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([ServerAddress].self, from: Data(#"["http://tasks.example.com/mcp"]"#.utf8))
        }
    }
}

struct OutgoingTaskTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func carriesWhatWasReviewedAndNothingElse() {
        let item = TaskItem(
            title: "  Send the report to Dana ", assignee: "Priya", startDate: date(2027, 1, 4), dueDate: date(2027, 1, 8),
            spokenAt: date(2026, 12, 27, hour: 14, minute: 5), quote: "Priya, send the report to Dana by Friday.",
            transcriptName: "2026-12-27 1400.txt"
        )
        let task = OutgoingTask(
            item, key: "key-1", includesQuote: true, calendar: Self.calendar, locale: Locale(identifier: "en_GB")
        )
        #expect(task.title == "Send the report to Dana")
        #expect(task.assignee == "Priya")
        #expect(task.start?.iso == "2027-01-04")
        #expect(task.due?.iso == "2027-01-08")
        #expect(task.notes == "“Priya, send the report to Dana by Friday.”\nHeard 27 Dec 2026 at 14:05.")
        #expect(task.key == "key-1")
    }

    @Test func whatWasSaidStaysBehindWhenAskedTo() {
        let item = TaskItem(title: "Call the venue", spokenAt: date(2026, 12, 27), quote: "Remind me to call the venue.")
        let task = OutgoingTask(item, key: "k", includesQuote: false, calendar: Self.calendar)
        #expect(task.notes == nil)
    }

    @Test func aTaskForTheSpeakerNamesNobody() {
        for assignee in ["Me", "me", " ME ", ""] {
            let task = OutgoingTask(TaskItem(title: "Call the venue", assignee: assignee), key: "k", includesQuote: true, calendar: Self.calendar)
            #expect(task.assignee == nil)
        }
    }

    @Test func aTaskTypedInByHandHasNoNotes() {
        let task = OutgoingTask(TaskItem(title: "Water the plants"), key: "k", includesQuote: true, calendar: Self.calendar)
        #expect(task.notes == nil)
        #expect(task.start == nil)
        #expect(task.due == nil)
    }

    @Test func aDayIsTheDayOnTheDevicesCalendar() {
        // Half past eleven at night in Toronto is already the next day in London. The task is due on Toronto's day.
        let day = OutgoingTask.Day(date(2027, 6, 14, hour: 23, minute: 30), calendar: Self.calendar)
        #expect(day.iso == "2027-06-14")
        #expect(day.startOfDay(in: Self.calendar) == "2027-06-14T00:00:00-04:00")
        #expect(OutgoingTask.Day(year: 2027, month: 1, day: 8).startOfDay(in: Self.calendar) == "2027-01-08T00:00:00-05:00")
        // The clocks go forward later that morning. At midnight it is still winter time.
        #expect(OutgoingTask.Day(year: 2027, month: 3, day: 14).startOfDay(in: Self.calendar) == "2027-03-14T00:00:00-05:00")
        var utc = Self.calendar
        utc.timeZone = .gmt
        #expect(OutgoingTask.Day(year: 2027, month: 1, day: 8).startOfDay(in: utc) == "2027-01-08T00:00:00Z")
    }
}

struct MindwtrProfileTests {
    private let profile = MindwtrProfile()

    /// The add tool as Mindwtr's server lists it when run with `--write=inbox`.
    private static func addTool(extra: [String] = [], without: [String] = []) -> RemoteTool {
        let names = Set(["title", "description", "dueDate", "startTime", "assignedTo", "tags", "priority"] + extra).subtracting(without)
        return RemoteTool(
            name: "mindwtr_add_task",
            summary: "Add a task to the Inbox.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, .object(["type": .string("string")])) })),
                "required": .array([.string("title")]),
                "additionalProperties": .bool(false),
            ])
        )
    }

    private static let listTool = RemoteTool(name: "mindwtr_list_tasks")

    private let task = OutgoingTask(
        title: "Send the report to Dana", assignee: "Priya",
        start: .init(year: 2027, month: 1, day: 4), due: .init(year: 2027, month: 1, day: 8),
        notes: "“Priya, send the report to Dana by Friday.”\nHeard 27 Dec 2026 at 14:05.", key: "key-1"
    )

    @Test func addsTheTaskWithItsFields() throws {
        let call = try profile.addCall(for: task, tools: [Self.listTool, Self.addTool()])
        #expect(call.tool == "mindwtr_add_task")
        #expect(call.arguments == [
            "title": .string("Send the report to Dana"),
            "assignedTo": .string("Priya"),
            "startTime": .string("2027-01-04"),
            "dueDate": .string("2027-01-08"),
            "description": .string("“Priya, send the report to Dana by Friday.”\nHeard 27 Dec 2026 at 14:05."),
        ])
    }

    /// Run with `--write=inbox`, the server refuses a task that tries to file itself. Nothing the profile sends does.
    @Test func sendsOnlyWhatTheInboxOnlyServerAccepts() throws {
        let inboxOnly: Set = [
            "title", "dueDate", "startTime", "recurrence", "contexts", "tags", "description", "priority", "energyLevel",
            "assignedTo", "timeEstimate", "attachments", "taskMode", "relativeStartOffset", "checklist", "textDirection",
            "location", "reviewAt", "suppressMindwtrReminders", "reminderPolicy", "repeatReminderMinutes",
            "dueReminderLeadMinutes", "startReminderLeadMinutes", "idempotencyKey",
        ]
        let everything = Self.addTool(extra: ["status", "projectId", "sectionId", "areaId", "quickAdd", "isFocusedToday", "idempotencyKey"])
        let call = try profile.addCall(for: task, tools: [everything])
        #expect(Set(call.arguments.keys).isSubset(of: inboxOnly))
    }

    @Test func aBareTaskSendsOnlyItsTitle() throws {
        let bare = OutgoingTask(title: "Water the plants", key: "k")
        #expect(try profile.addCall(for: bare, tools: [Self.addTool()]).arguments == ["title": .string("Water the plants")])
    }

    @Test func whatAnOlderServerHasNoPlaceForGoesInTheNotes() throws {
        let call = try profile.addCall(for: task, tools: [Self.addTool(without: ["assignedTo", "startTime"])])
        #expect(call.arguments["assignedTo"] == nil)
        #expect(call.arguments["startTime"] == nil)
        #expect(call.arguments["dueDate"] == .string("2027-01-08"))
        #expect(call.arguments["description"] == .string(
            "For Priya.\nStarts 2027-01-04.\n“Priya, send the report to Dana by Friday.”\nHeard 27 Dec 2026 at 14:05."
        ))
    }

    @Test func aTitleTooLongForMindwtrIsCutAndKeptWholeInTheNotes() throws {
        let long = String(repeating: "word ", count: 120) + "end"
        let call = try profile.addCall(for: OutgoingTask(title: long, key: "k"), tools: [Self.addTool()])
        let title = try #require(call.arguments["title"]?.string)
        #expect(title.count == 500)
        #expect(title.hasSuffix("…"))
        #expect(call.arguments["description"] == .string(long))
    }

    @Test func aServerThatRemembersRepeatsIsGivenTheKey() throws {
        let plain = try profile.addCall(for: task, tools: [Self.addTool()])
        #expect(plain.arguments["idempotencyKey"] == nil)
        #expect(!profile.isSafeToRepeat(plain))

        let remembering = try profile.addCall(for: task, tools: [Self.addTool(extra: ["idempotencyKey"])])
        #expect(remembering.arguments["idempotencyKey"] == .string("key-1"))
        #expect(profile.isSafeToRepeat(remembering))
    }

    @Test func aServerWithoutTheToolIsNotMindwtr() {
        #expect(throws: ProfileProblem.toolMissing("mindwtr_add_task")) {
            try profile.addCall(for: task, tools: [RemoteTool(name: "create_issue")])
        }
    }

    @Test func readsTheNewTasksIDFromTheAnswer() {
        let reply = ToolReply(texts: ["""
            {
              "task": {
                "status": "inbox",
                "id": "9fb905d6-7bb1-45e3-b228-235ba9b7326a",
                "title": "Send the report to Dana"
              }
            }
            """])
        #expect(profile.remoteID(in: reply) == "9fb905d6-7bb1-45e3-b228-235ba9b7326a")
        #expect(profile.remoteID(in: ToolReply(texts: ["ok"])) == nil)
        #expect(profile.remoteID(in: ToolReply(structured: .object(["task": .object(["id": .string("abc")])]))) == "abc")
    }

    @Test func tellsAProblemWithTheTaskFromAProblemWithTheServer() {
        let readOnly = ToolReply(
            texts: [#"{"error": "Database opened read-only. Start the server with --write to enable edits.", "code": "read_only"}"#],
            isError: true
        )
        guard case .everyTask(let why) = profile.refusal(in: readOnly) else {
            Issue.record("A read-only server stops every task")
            return
        }
        #expect(why.contains("--write=inbox"))

        let invalid = ToolReply(
            texts: ["MCP error -32602: Input validation error: Invalid arguments for tool mindwtr_add_task: Too small"],
            isError: true
        )
        #expect(profile.refusal(in: invalid) == .thisTask(
            "MCP error -32602: Input validation error: Invalid arguments for tool mindwtr_add_task: Too small"
        ))

        let broken = ToolReply(texts: [#"{"error": "Mindwtr database not found at: /x\nPlease ensure…", "code": "internal_error"}"#], isError: true)
        #expect(profile.refusal(in: broken) == .everyTask("Mindwtr database not found at: /x"))
    }

    @Test func whatTheServerSaysIsCutToFitAndNeverMoreThanText() {
        let rambling = ToolReply(texts: [String(repeating: "x", count: 5000)], isError: true)
        guard case .thisTask(let why) = profile.refusal(in: rambling) else {
            Issue.record("Expected the task to be refused")
            return
        }
        #expect(why.count == 241)
        #expect(profile.refusal(in: ToolReply(isError: true)) == .thisTask("The server didn't say why."))
    }

    // MARK: Was it added?

    @Test func asksForWhatWasAddedLatelyWhereverItHasBeenFiled() {
        #expect(profile.recentCall(tools: [Self.addTool()]) == nil)
        let call = profile.recentCall(tools: [Self.addTool(), Self.listTool])
        #expect(call?.tool == "mindwtr_list_tasks")
        #expect(call?.arguments["status"] == .string("all"))
        #expect(call?.arguments["sortBy"] == .string("createdAt"))
        #expect(call?.arguments["sortOrder"] == .string("desc"))
    }

    private func listing(_ tasks: [[String: JSONValue]]) -> ToolReply {
        ToolReply(structured: .object(["tasks": .array(tasks.map(JSONValue.object))]))
    }

    @Test func findsATaskThatArrivedAfterAll() throws {
        let call = try profile.addCall(for: task, tools: [Self.addTool()])
        let since = try Date("2026-12-28T02:27:50Z", strategy: .iso8601)
        let arrived: [String: JSONValue] = [
            "id": .string("abc"), "title": call.arguments["title"]!, "description": call.arguments["description"]!,
            "dueDate": .string("2027-01-08"), "createdAt": .string("2026-12-28T02:27:52.588Z"),
        ]
        #expect(profile.search(for: call, addedSince: since, in: listing([arrived])) == .arrived(remoteID: "abc"))

        // The same words from another day are another task.
        var earlier = arrived
        earlier["createdAt"] = .string("2026-12-20T09:00:00.000Z")
        #expect(profile.search(for: call, addedSince: since, in: listing([earlier])) == .notThere)

        var other = arrived
        other["title"] = .string("Send the report to Sam")
        #expect(profile.search(for: call, addedSince: since, in: listing([other])) == .notThere)

        var differentNotes = arrived
        differentNotes["description"] = .string("Something else")
        #expect(profile.search(for: call, addedSince: since, in: listing([differentNotes])) == .notThere)

        #expect(profile.search(for: call, addedSince: since, in: listing([])) == .notThere)
    }

    @Test func allowsForClocksThatDisagreeALittle() throws {
        let call = try profile.addCall(for: OutgoingTask(title: "Call the venue", key: "k"), tools: [Self.addTool()])
        let since = try Date("2026-12-28T02:30:00Z", strategy: .iso8601)
        let slow: [String: JSONValue] = ["id": .string("abc"), "title": .string("Call the venue"), "createdAt": .string("2026-12-28T02:28:30.000Z")]
        #expect(profile.search(for: call, addedSince: since, in: listing([slow])) == .arrived(remoteID: "abc"))
        let tooEarly: [String: JSONValue] = ["id": .string("abc"), "title": .string("Call the venue"), "createdAt": .string("2026-12-28T02:20:00.000Z")]
        #expect(profile.search(for: call, addedSince: since, in: listing([tooEarly])) == .notThere)
    }

    @Test func anAnswerItCannotReadSettlesNothing() throws {
        let call = try profile.addCall(for: task, tools: [Self.addTool()])
        #expect(profile.search(for: call, addedSince: .now, in: ToolReply(texts: ["not json"])) == .cannotTell)
        #expect(profile.search(for: call, addedSince: .now, in: ToolReply(texts: [#"{"tasks": []}"#], isError: true)) == .cannotTell)
    }
}

struct MappedToolProfileTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }()

    private static func tool(_ name: String, _ arguments: [String: JSONValue], required: [String] = []) -> RemoteTool {
        RemoteTool(name: name, inputSchema: .object([
            "properties": .object(arguments),
            "required": .array(required.map(JSONValue.string)),
        ]))
    }

    private static let string = JSONValue.object(["type": .string("string")])
    private static let issues = tool("create_issue", [
        "title": string, "description": string, "assignee": string, "teamId": string,
        "dueDate": .object(["type": .string("string"), "format": .string("date")]),
    ], required: ["title"])

    private let task = OutgoingTask(
        title: "Send the report to Dana", assignee: "Priya",
        start: .init(year: 2027, month: 1, day: 4), due: .init(year: 2027, month: 1, day: 8),
        notes: "“Priya, send the report to Dana by Friday.”", key: "key-1"
    )

    @Test func guessesWhichToolAddsATaskAndWhereItsPartsGo() {
        let tools = [
            Self.tool("list_issues", ["query": Self.string]),
            Self.tool("delete_issue", ["id": Self.string]),
            Self.issues,
        ]
        #expect(ToolMapping.suggestion(from: tools) == ToolMapping(
            tool: "create_issue", title: "title", notes: "description", due: "dueDate", start: nil, assignee: "assignee"
        ))

        let todos = Self.tool("add-todo", ["content": Self.string, "due_string": Self.string, "note": Self.string])
        #expect(ToolMapping.suggestion(from: [todos]) == ToolMapping(
            tool: "add-todo", title: "content", notes: "note", due: "due_string", start: nil, assignee: nil
        ))
    }

    @Test func guessesNothingWhereNothingLooksLikeAddingATask() {
        #expect(ToolMapping.suggestion(from: [Self.tool("search", ["query": Self.string])]) == nil)
        // It sounds right, but there is nowhere to put a title.
        #expect(ToolMapping.suggestion(from: [Self.tool("create_task", ["projectId": Self.string])]) == nil)
        #expect(ToolMapping.suggestion(from: []) == nil)
    }

    @Test func fillsTheArgumentsThePersonChose() throws {
        let mapping = ToolMapping(tool: "create_issue", title: "title", notes: "description", due: "dueDate", start: nil, assignee: "assignee")
        let call = try MappedToolProfile(mapping: mapping, calendar: Self.calendar).addCall(for: task, tools: [Self.issues])
        #expect(call.tool == "create_issue")
        #expect(call.arguments == [
            "title": .string("Send the report to Dana"),
            "assignee": .string("Priya"),
            "dueDate": .string("2027-01-08"),
            // The start date has no argument of its own, so it is not lost.
            "description": .string("Starts 2027-01-04.\n“Priya, send the report to Dana by Friday.”"),
        ])
    }

    @Test func withOnlyATitleMappedOnlyTheTitleIsSent() throws {
        let mapping = ToolMapping(tool: "create_issue", title: "title")
        let call = try MappedToolProfile(mapping: mapping, calendar: Self.calendar).addCall(for: task, tools: [Self.issues])
        #expect(call.arguments == ["title": .string("Send the report to Dana")])
    }

    @Test func givesADateAndTimeToAServerThatAsksForOne() throws {
        let timed = Self.tool("create_task", [
            "name": Self.string,
            "due_at": .object(["type": .string("string"), "format": .string("date-time")]),
        ])
        let mapping = ToolMapping(tool: "create_task", title: "name", due: "due_at")
        let call = try MappedToolProfile(mapping: mapping, calendar: Self.calendar).addCall(for: task, tools: [timed])
        #expect(call.arguments["due_at"] == .string("2027-01-08T00:00:00-05:00"))
    }

    @Test func stopsWhenTheServerHasChangedSinceItWasSetUp() {
        let mapping = ToolMapping(tool: "create_issue", title: "title", notes: "body")
        #expect(throws: ProfileProblem.argumentMissing(tool: "create_issue", argument: "body")) {
            try MappedToolProfile(mapping: mapping).addCall(for: task, tools: [Self.issues])
        }
        #expect(throws: ProfileProblem.toolMissing("create_issue")) {
            try MappedToolProfile(mapping: mapping).addCall(for: task, tools: [])
        }
    }

    @Test func findsTheNewTasksIDWhereServersUsuallyPutIt() {
        let profile = MappedToolProfile(mapping: ToolMapping(tool: "t", title: "title"))
        #expect(profile.remoteID(in: ToolReply(texts: [#"{"id": "ISS-12"}"#])) == "ISS-12")
        #expect(profile.remoteID(in: ToolReply(texts: [#"{"id": 4211}"#])) == "4211")
        #expect(profile.remoteID(in: ToolReply(structured: .object(["issue": .object(["id": .string("abc")])]))) == "abc")
        #expect(profile.remoteID(in: ToolReply(texts: ["Created."])) == nil)
    }

    @Test func cannotAskAnUnknownServerWhetherATaskArrived() throws {
        let profile = MappedToolProfile(mapping: ToolMapping(tool: "create_issue", title: "title"))
        let call = try profile.addCall(for: task, tools: [Self.issues])
        #expect(profile.recentCall(tools: [Self.issues]) == nil)
        #expect(!profile.isSafeToRepeat(call))
        #expect(profile.search(for: call, addedSince: .now, in: ToolReply()) == .cannotTell)
    }
}

struct ConnectionFailureTests {
    @Test func aRefusedTokenIsNotTheSameAsAServerThatIsDown() {
        #expect(MCPConnector.failure(status: 401, retryAfter: nil) == .unauthorized)
        #expect(MCPConnector.failure(status: 403, retryAfter: nil) == .unauthorized)
        #expect(MCPConnector.failure(status: 429, retryAfter: "42") == .busy(retryAfter: 42))
        #expect(MCPConnector.failure(status: 429, retryAfter: nil) == .busy(retryAfter: nil))
        guard case .refused = MCPConnector.failure(status: 404, retryAfter: nil) else {
            Issue.record("Nothing at the address is a definite no")
            return
        }
    }

    /// The difference decides whether a task is simply sent again or looked for first.
    @Test func tellsWhetherTheRequestCanHaveArrived() {
        for code in [URLError.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                     .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                     .serverCertificateHasBadDate, .appTransportSecurityRequiresSecureConnection] {
            guard case .unreachable = MCPConnector.failure(from: URLError(code)) else {
                Issue.record("\(code) happens before anything is sent")
                continue
            }
        }
        for code in [URLError.timedOut, .networkConnectionLost, .badServerResponse, .cannotParseResponse] {
            guard case .noAnswer = MCPConnector.failure(from: URLError(code)) else {
                Issue.record("\(code) can happen after the server has the request")
                continue
            }
        }
        for status in [408, 500, 502, 503, 504] {
            guard case .noAnswer = MCPConnector.failure(status: status, retryAfter: nil) else {
                Issue.record("\(status) can come after the server has the request")
                continue
            }
        }
    }

    /// The system refuses unencrypted connections unless an app asks for exceptions. This app asks for none.
    @Test func theAppAsksForNoExceptionsToEncryptedConnections() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") == nil)
    }

    @Test func theConnectionKeepsNothingOnTheDevice() {
        let configuration = MCPConnector.configuration(patience: .seconds(30))
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.tlsMinimumSupportedProtocolVersion.rawValue >= tls_protocol_version_t.TLSv12.rawValue)
        #expect(configuration.timeoutIntervalForRequest == 30)
    }
}
