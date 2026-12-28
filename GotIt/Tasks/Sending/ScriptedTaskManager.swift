#if DEBUG
import Foundation
import SwiftData

/// Stands in for a task manager's server in previews and UI tests. Nothing touches the network.
/// It answers as Mindwtr's server does, and takes whatever task it is given.
nonisolated struct ScriptedConnector: TaskManagerConnector {
    /// The one token it turns away, for seeing what that looks like.
    static let wrongToken = "wrong-token"

    func connect(to address: ServerAddress, token: String?) async throws(ServerFailure) -> any TaskManagerSession {
        if token == Self.wrongToken { throw .unauthorized }
        return Session()
    }

    private struct Session: TaskManagerSession {
        let serverName: String? = "mindwtr-mcp 1.1.17"

        func tools() async throws(ServerFailure) -> [RemoteTool] {
            let arguments = ["title", "description", "dueDate", "startTime", "assignedTo"]
            return [
                RemoteTool(
                    name: MindwtrProfile.addTool,
                    summary: "Add a task to the Inbox.",
                    inputSchema: .object([
                        "properties": .object(Dictionary(uniqueKeysWithValues: arguments.map { ($0, .object(["type": .string("string")])) })),
                        "required": .array([.string("title")]),
                    ])
                ),
                RemoteTool(name: MindwtrProfile.listTool, summary: "List tasks."),
            ]
        }

        func call(_ call: ToolCall) async throws(ServerFailure) -> ToolReply {
            switch call.tool {
            case MindwtrProfile.addTool:
                ToolReply(texts: [#"{"task": {"id": "scripted-task"}}"#])
            default:
                ToolReply(texts: [#"{"tasks": []}"#])
            }
        }

        func close() async {}
    }
}

extension TaskManagerSettings {
    /// Settings that are forgotten when the app closes, and never touch the keychain.
    static func temporary() -> TaskManagerSettings {
        let suite = "dev.drc.gotit.scripted"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return TaskManagerSettings(defaults: UserDefaults(suiteName: suite) ?? .standard, secrets: TemporarySecretStore())
    }
}

extension TaskSendingCoordinator {
    /// A coordinator for previews: connected to nothing, sending nothing.
    static func preview(container: ModelContainer, settings: TaskManagerSettings = .temporary()) -> TaskSendingCoordinator {
        TaskSendingCoordinator(settings: settings, container: container, sender: ServerTaskSender(connector: ScriptedConnector()))
    }
}
#endif
