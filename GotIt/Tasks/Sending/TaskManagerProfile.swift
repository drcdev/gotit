import Foundation

/// How one kind of task manager is asked to take a task.
///
/// This is where another task manager is added: a profile says which of the server's tools adds a
/// task and how the task's fields become that tool's arguments. It is plain code that reads the
/// server's list of tools and builds one request. It never talks to the server itself.
nonisolated protocol TaskManagerProfile: Sendable {
    /// The request that adds `task`, for a server that offers `tools`.
    func addCall(for task: OutgoingTask, tools: [RemoteTool]) throws(ProfileProblem) -> ToolCall

    /// Whether the server can tell a repeat of `call` from a new task, so that sending it twice adds it once.
    func isSafeToRepeat(_ call: ToolCall) -> Bool

    /// What the server calls the task it made, if its answer says.
    func remoteID(in reply: ToolReply) -> String?

    /// Why the server would not add the task, from an answer that says it could not.
    func refusal(in reply: ToolReply) -> Refusal

    /// A request that lists what the server was given lately. It is asked before a task is sent a second
    /// time after the first try went unanswered. Nil when this server cannot be asked.
    func recentCall(tools: [RemoteTool]) -> ToolCall?

    /// Whether the answer to `recentCall` shows that what `call` adds arrived at or after `since`.
    func search(for call: ToolCall, addedSince since: Date, in reply: ToolReply) -> Sighting
}

nonisolated enum ProfileProblem: Error, Equatable {
    /// The server has no tool by the name this profile uses.
    case toolMissing(String)
    /// The tool is there and no longer takes an argument the profile was set up to fill.
    case argumentMissing(tool: String, argument: String)
}

nonisolated enum Refusal: Equatable, Sendable {
    /// Something about this task. Others may still go through.
    case thisTask(String)
    /// Something about the server or how it is set up. No task will go through until it changes.
    case everyTask(String)
}

nonisolated enum Sighting: Equatable, Sendable {
    case arrived(remoteID: String?)
    case notThere
    case cannotTell
}

nonisolated extension TaskManagerProfile {
    func isSafeToRepeat(_ call: ToolCall) -> Bool { false }

    func recentCall(tools: [RemoteTool]) -> ToolCall? { nil }

    func search(for call: ToolCall, addedSince since: Date, in reply: ToolReply) -> Sighting { .cannotTell }

    func refusal(in reply: ToolReply) -> Refusal {
        .thisTask(Self.message(in: reply))
    }

    /// What a server said went wrong, cut to a length that fits on screen.
    /// It is only ever shown as text.
    static func message(in reply: ToolReply) -> String {
        let said = reply.json?["error"]?.string
            ?? reply.json?["message"]?.string
            ?? reply.texts.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? "The server didn't say why."
        let line = said.split(whereSeparator: \.isNewline).first.map(String.init) ?? said
        return line.count > 240 ? line.prefix(240) + "…" : line
    }
}

// MARK: - Mindwtr

/// Mindwtr, through its official server, `mindwtr-mcp`.
///
/// Only arguments that the server's add-to-Inbox-only mode accepts are sent, so the server can be run
/// with `--write=inbox`, where it can do nothing but take new tasks. The task lands in the Inbox and
/// is filed from there in Mindwtr, as with anything else captured.
nonisolated struct MindwtrProfile: TaskManagerProfile {
    static let addTool = "mindwtr_add_task"
    static let listTool = "mindwtr_list_tasks"
    /// The longest title the server takes.
    static let longestTitle = 500
    /// How far the server's clock and this device's may disagree before an arrival is doubted.
    var clockAllowance: TimeInterval = 120

    func addCall(for task: OutgoingTask, tools: [RemoteTool]) throws(ProfileProblem) -> ToolCall {
        guard let tool = tools.first(where: { $0.name == Self.addTool }) else {
            throw .toolMissing(Self.addTool)
        }
        // The server refuses an argument it does not know. An older server that lacks one of these
        // still gets the task, with the fact written into the notes instead.
        let takes = tool.argumentNames
        var arguments: [String: JSONValue] = [:]
        var notes: [String] = []

        if task.title.count > Self.longestTitle {
            arguments["title"] = .string(task.title.prefix(Self.longestTitle - 1) + "…")
            notes.append(task.title)
        } else {
            arguments["title"] = .string(task.title)
        }
        if let assignee = task.assignee {
            if takes.contains("assignedTo") { arguments["assignedTo"] = .string(assignee) } else { notes.append("For \(assignee).") }
        }
        if let start = task.start {
            if takes.contains("startTime") { arguments["startTime"] = .string(start.iso) } else { notes.append("Starts \(start.iso).") }
        }
        if let due = task.due {
            if takes.contains("dueDate") { arguments["dueDate"] = .string(due.iso) } else { notes.append("Due \(due.iso).") }
        }
        if let said = task.notes { notes.append(said) }
        if !notes.isEmpty, takes.contains("description") {
            arguments["description"] = .string(notes.joined(separator: "\n"))
        }
        // Mindwtr's desktop app, reached through its own local interface, remembers this for a week.
        if takes.contains("idempotencyKey") { arguments["idempotencyKey"] = .string(task.key) }
        return ToolCall(tool: Self.addTool, arguments: arguments)
    }

    func isSafeToRepeat(_ call: ToolCall) -> Bool {
        call.arguments["idempotencyKey"] != nil
    }

    func remoteID(in reply: ToolReply) -> String? {
        reply.json?["task"]?["id"]?.string
    }

    func refusal(in reply: ToolReply) -> Refusal {
        let message = Self.message(in: reply)
        switch reply.json?["code"]?.string {
        case "read_only":
            return .everyTask("The Mindwtr server is read-only. Start it with --write=inbox so that it can take new tasks.")
        case "internal_error", "idempotency_capacity":
            return .everyTask(message)
        default:
            return .thisTask(message)
        }
    }

    func recentCall(tools: [RemoteTool]) -> ToolCall? {
        guard tools.contains(where: { $0.name == Self.listTool }) else { return nil }
        return ToolCall(tool: Self.listTool, arguments: [
            // Wherever it has been filed since, in case the Inbox was cleared in the meantime.
            "status": .string("all"),
            "sortBy": .string("createdAt"),
            "sortOrder": .string("desc"),
            "limit": .number(50),
        ])
    }

    func search(for call: ToolCall, addedSince since: Date, in reply: ToolReply) -> Sighting {
        guard !reply.isError, let listed = reply.json?["tasks"]?.array else { return .cannotTell }
        let sent = call.arguments
        let earliest = since.addingTimeInterval(-clockAllowance)
        for candidate in listed {
            guard
                let created = candidate["createdAt"]?.string.flatMap(Self.date), created >= earliest,
                candidate["title"] == sent["title"],
                (candidate["description"]?.string ?? "") == (sent["description"]?.string ?? ""),
                candidate["dueDate"]?.string == sent["dueDate"]?.string
            else { continue }
            return .arrived(remoteID: candidate["id"]?.string)
        }
        return .notThere
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601.year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: true).timeSeparator(.colon).timeZone(separator: .omitted)))
            ?? (try? Date(text, strategy: .iso8601))
    }
}

// MARK: - Any other server

/// Which of a server's tools adds a task and which of its arguments takes what, for a task manager
/// the app has no profile for. It is chosen once, by the person setting up the connection.
nonisolated struct ToolMapping: Hashable, Codable, Sendable {
    var tool: String
    /// The argument that takes the title. The only one a task cannot go without.
    var title: String
    var notes: String?
    var due: String?
    var start: String?
    var assignee: String?

    /// A first guess from the names a server uses, for the person to check and correct.
    /// Nil when nothing the server offers looks like adding a task.
    static func suggestion(from tools: [RemoteTool]) -> ToolMapping? {
        let verbs = ["add", "create", "new", "capture"]
        let things = ["task", "todo", "to_do", "issue", "item", "reminder", "card", "ticket"]
        func words(_ name: String) -> String { name.lowercased() }
        let candidates = tools.filter { tool in
            let name = words(tool.name)
            return verbs.contains(where: name.contains) && things.contains(where: name.contains)
        }
        // Of the tools that sound right, the first that has somewhere to put a title.
        for tool in candidates {
            if let mapping = suggestion(for: tool) { return mapping }
        }
        return nil
    }

    /// The likeliest arguments of `tool` for each field. Nil when it has nowhere to put a title.
    static func suggestion(for tool: RemoteTool) -> ToolMapping? {
        let names = tool.argumentNames
        func pick(_ wanted: [String]) -> String? {
            let plain = Dictionary(names.map { ($0.lowercased().filter(\.isLetter), $0) }, uniquingKeysWith: { first, _ in first })
            return wanted.lazy.compactMap { plain[$0] }.first
        }
        guard let title = pick(["title", "name", "content", "summary", "subject", "text"]) else { return nil }
        return ToolMapping(
            tool: tool.name,
            title: title,
            notes: pick(["description", "notes", "note", "body", "details", "comment"]).flatMap { $0 == title ? nil : $0 },
            due: pick(["duedate", "due", "dueon", "dueat", "deadline", "duestring"]),
            start: pick(["startdate", "starttime", "start", "starton", "startat", "deferdate", "scheduled"]),
            assignee: pick(["assignedto", "assignee", "assigneename", "owner", "delegate"])
        )
    }
}

/// A task manager reached through a mapping the person chose.
nonisolated struct MappedToolProfile: TaskManagerProfile {
    var mapping: ToolMapping
    var calendar = Calendar.current

    func addCall(for task: OutgoingTask, tools: [RemoteTool]) throws(ProfileProblem) -> ToolCall {
        guard let tool = tools.first(where: { $0.name == mapping.tool }) else {
            throw .toolMissing(mapping.tool)
        }
        let takes = tool.argumentNames
        for argument in [mapping.title, mapping.notes, mapping.due, mapping.start, mapping.assignee].compactMap({ $0 })
        where !takes.contains(argument) {
            // The server has changed since the mapping was made. Better to stop than to send half a task.
            throw .argumentMissing(tool: tool.name, argument: argument)
        }

        var arguments: [String: JSONValue] = [mapping.title: .string(task.title)]
        // A field with no argument of its own is written into the notes, so that it is not lost.
        var notes: [String] = []
        if let assignee = task.assignee {
            if let argument = mapping.assignee { arguments[argument] = .string(assignee) } else { notes.append("For \(assignee).") }
        }
        if let start = task.start {
            if let argument = mapping.start { arguments[argument] = day(start, for: tool.argument(argument)) } else { notes.append("Starts \(start.iso).") }
        }
        if let due = task.due {
            if let argument = mapping.due { arguments[argument] = day(due, for: tool.argument(argument)) } else { notes.append("Due \(due.iso).") }
        }
        if let said = task.notes { notes.append(said) }
        if let argument = mapping.notes, !notes.isEmpty {
            arguments[argument] = .string(notes.joined(separator: "\n"))
        }
        return ToolCall(tool: tool.name, arguments: arguments)
    }

    /// A day in the form the server's own description of the argument asks for.
    private func day(_ day: OutgoingTask.Day, for schema: JSONValue?) -> JSONValue {
        .string(schema?["format"]?.string == "date-time" ? day.startOfDay(in: calendar) : day.iso)
    }

    func remoteID(in reply: ToolReply) -> String? {
        guard let answer = reply.json else { return nil }
        // Servers differ. The id is looked for where most put it: at the top, or one level in.
        if let id = Self.id(in: answer) { return id }
        return answer.object?.values.lazy.compactMap(Self.id).first
    }

    private static func id(in value: JSONValue) -> String? {
        switch value["id"] {
        case .string(let id): id
        case .number(let id): Int(exactly: id).map(String.init) ?? String(id)
        default: nil
        }
    }
}
