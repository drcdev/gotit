import Foundation

/// What became of one try at sending a task.
nonisolated enum SendResult: Equatable, Sendable {
    /// The task manager has it.
    case sent(remoteID: String?)
    /// The task manager would not take this task, and nothing was added. Other tasks may still go.
    case rejected(String)
    /// Nothing was added, and nothing will be until something is put right.
    case blocked(Block)
    /// Nothing was added this time. It is worth trying again, after `retryAfter` seconds if the server asked.
    case later(String, retryAfter: TimeInterval?)
    /// The task was sent and no answer came back. The server can be asked whether it arrived, and will
    /// be before the task is sent again.
    case unanswered(String)
    /// The task was sent and no answer came back, and this server cannot be asked whether it arrived.
    /// Only the person can say whether to send it again.
    case unconfirmed(String)

    enum Block: Equatable, Sendable {
        /// The server turned the access token away.
        case unauthorized
        /// The address, the server's settings or the choice of tool is wrong.
        case setup(String)
    }
}

/// Sends one reviewed task to a task manager.
nonisolated protocol TaskSender: Sendable {
    /// - Parameter unansweredSince: When this task was first sent without an answer coming back, if it was.
    ///   It is then looked for on the server before it is sent again.
    func send(
        _ task: OutgoingTask, to connection: TaskManagerConnection, token: String?, unansweredSince: Date?
    ) async -> SendResult
}

/// Sends a task by asking the task manager's server to run its add-a-task tool.
///
/// The request is put together by the connection's profile from the reviewed task and nothing else.
/// What the server says in return is read for two things only: the new task's id, and why it failed.
nonisolated struct ServerTaskSender: TaskSender {
    let connector: any TaskManagerConnector

    func send(
        _ task: OutgoingTask, to connection: TaskManagerConnection, token: String?, unansweredSince: Date?
    ) async -> SendResult {
        guard let profile = connection.profile else {
            return .blocked(.setup("No tool has been chosen for adding tasks. Disconnect the task manager and connect it again."))
        }
        let session: any TaskManagerSession
        do {
            session = try await connector.connect(to: connection.address, token: token)
        } catch {
            return Self.nothingSent(error)
        }
        let result = await deliver(task, with: profile, over: session, unansweredSince: unansweredSince)
        await session.close()
        return result
    }

    private func deliver(
        _ task: OutgoingTask, with profile: any TaskManagerProfile, over session: any TaskManagerSession,
        unansweredSince: Date?
    ) async -> SendResult {
        let tools: [RemoteTool]
        do {
            tools = try await session.tools()
        } catch {
            return Self.nothingSent(error)
        }
        let call: ToolCall
        do {
            call = try profile.addCall(for: task, tools: tools)
        } catch {
            return .blocked(.setup(Self.explain(error)))
        }
        let canCheck = profile.isSafeToRepeat(call) || profile.recentCall(tools: tools) != nil

        // Sent before with no answer: find out whether it arrived, so that it is not added twice.
        if let unansweredSince, !profile.isSafeToRepeat(call) {
            guard let recent = profile.recentCall(tools: tools) else {
                return .unconfirmed("It was sent, and no answer came back.")
            }
            let listed: ToolReply
            do {
                listed = try await session.call(recent)
            } catch {
                return Self.nothingSent(error)
            }
            switch profile.search(for: call, addedSince: unansweredSince, in: listed) {
            case .arrived(let remoteID): return .sent(remoteID: remoteID)
            case .notThere: break
            case .cannotTell: return .unconfirmed("It was sent, and the server couldn't say whether it arrived.")
            }
        }

        do {
            let reply = try await session.call(call)
            guard !reply.isError else {
                switch profile.refusal(in: reply) {
                case .thisTask(let why): return .rejected(why)
                case .everyTask(let why): return .blocked(.setup(why))
                }
            }
            return .sent(remoteID: profile.remoteID(in: reply))
        } catch {
            switch error {
            case .unreachable(let why): return .later(why, retryAfter: nil)
            case .busy(let retryAfter): return .later(error.explanation, retryAfter: retryAfter)
            case .unauthorized: return .blocked(.unauthorized)
            case .refused(let why): return .rejected(why)
            case .noAnswer(let why): return canCheck ? .unanswered(why) : .unconfirmed(why)
            }
        }
    }

    /// What a failure means when it happened before the task itself was sent: nothing was added, whatever went wrong.
    private static func nothingSent(_ failure: ServerFailure) -> SendResult {
        switch failure {
        case .unreachable(let why), .noAnswer(let why): .later(why, retryAfter: nil)
        case .busy(let retryAfter): .later(failure.explanation, retryAfter: retryAfter)
        case .unauthorized: .blocked(.unauthorized)
        case .refused(let why): .blocked(.setup(why))
        }
    }

    private static func explain(_ problem: ProfileProblem) -> String {
        switch problem {
        case .toolMissing(let tool):
            "The server has no tool called “\(tool)”. Check that the address is the right task manager's."
        case .argumentMissing(let tool, let argument):
            "The server's “\(tool)” tool no longer takes “\(argument)”. Disconnect the task manager and connect it again."
        }
    }
}
