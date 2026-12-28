import Foundation
import SwiftUI

// What the app needs from a task manager's server, and nothing else. `MCPConnector` provides it over
// the Model Context Protocol. Tests and previews provide it from memory.

/// Where a task manager's server is.
///
/// Only an `https` address is one. Tasks and the access token cross the network, so there is no
/// way to make a connection that is not encrypted, not even for testing.
nonisolated struct ServerAddress: Hashable, Sendable {
    let url: URL

    enum Problem: Error, Equatable {
        case notAnAddress
        /// It does not start with `https://`.
        case notEncrypted
        /// It has a user name or password in it, which would be sent and stored in the open.
        case hasCredentials
    }

    init(_ text: String) throws(Problem) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let parts = URLComponents(string: trimmed),
            let scheme = parts.scheme?.lowercased(),
            let host = parts.host, !host.isEmpty
        else {
            throw .notAnAddress
        }
        guard scheme == "https" else { throw .notEncrypted }
        guard parts.user == nil, parts.password == nil else { throw .hasCredentials }
        var cleaned = parts
        cleaned.scheme = scheme
        // A fragment is never sent to a server, so it is not part of where the server is.
        cleaned.fragment = nil
        guard let url = cleaned.url else { throw .notAnAddress }
        self.url = url
    }

    var host: String { url.host() ?? "" }

    /// The scheme, host and port: what a token belongs to. A token kept for one is never sent to another.
    var origin: String {
        let port = url.port.map { ":\($0)" } ?? ""
        return "https://\(host.lowercased())\(port)"
    }
}

extension ServerAddress: Codable {
    nonisolated init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do {
            try self.init(text)
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\(error)"))
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(url.absoluteString)
    }
}

/// Something a server can be asked to do, as the server describes it.
///
/// Everything here was written by the server. It is shown to the person setting up a connection
/// and compared against what the app expects. Nothing in it is ever followed as an instruction.
nonisolated struct RemoteTool: Hashable, Sendable {
    var name: String
    var summary = ""
    /// A JSON Schema for the arguments it takes.
    var inputSchema = JSONValue.object([:])

    /// The names of the arguments it takes.
    var argumentNames: Set<String> {
        Set(inputSchema["properties"]?.object?.keys.map { $0 } ?? [])
    }

    /// The arguments it will not do without.
    var requiredArguments: Set<String> {
        Set(inputSchema["required"]?.array?.compactMap(\.string) ?? [])
    }

    /// The server's description of one argument.
    func argument(_ name: String) -> JSONValue? {
        inputSchema["properties"]?[name]
    }
}

/// One request to a server: which tool, and with what.
nonisolated struct ToolCall: Hashable, Sendable {
    var tool: String
    var arguments: [String: JSONValue] = [:]
}

/// What a tool answered.
nonisolated struct ToolReply: Hashable, Sendable {
    /// The text it answered with, a piece at a time.
    var texts: [String] = []
    /// The answer as data, from a server that gives one.
    var structured: JSONValue?
    /// Whether the tool said it could not do what was asked.
    var isError = false

    /// The answer as JSON, whichever way the server gave it.
    var json: JSONValue? {
        structured ?? texts.lazy.compactMap { JSONValue(parsing: $0) }.first
    }
}

/// Why a server could not be used.
nonisolated enum ServerFailure: Error, Equatable {
    /// The request never reached the server, so nothing there can have changed.
    case unreachable(String)
    /// The server turned the access token away, or wanted one and got none.
    case unauthorized
    /// The server is turning requests away for now. `retryAfter` is how long it asked for, in seconds.
    case busy(retryAfter: TimeInterval?)
    /// The server answered, and the answer was no.
    case refused(String)
    /// The request was sent and no answer came back. It may or may not have been carried out.
    case noAnswer(String)

    var explanation: String {
        switch self {
        case .unreachable(let why), .refused(let why), .noAnswer(let why): why
        case .unauthorized: "The server didn't accept the access token."
        case .busy: "The server is turning requests away for now."
        }
    }
}

/// An open connection to a task manager's server.
nonisolated protocol TaskManagerSession: Sendable {
    /// What the server calls itself, if it says.
    var serverName: String? { get }

    /// Every tool the server offers.
    func tools() async throws(ServerFailure) -> [RemoteTool]

    func call(_ call: ToolCall) async throws(ServerFailure) -> ToolReply

    func close() async
}

/// Opens connections to task managers' servers.
nonisolated protocol TaskManagerConnector: Sendable {
    /// - Parameter token: Sent to `address` and nowhere else. Nil for a server that asks for none.
    func connect(to address: ServerAddress, token: String?) async throws(ServerFailure) -> any TaskManagerSession
}

extension EnvironmentValues {
    /// How the app reaches a task manager's server. Previews and UI tests put a stand-in here.
    @Entry var taskManagerConnector: any TaskManagerConnector = MCPConnector()
}
