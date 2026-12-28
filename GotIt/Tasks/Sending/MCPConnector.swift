import Foundation
import MCP

/// Reaches a task manager's server over the Model Context Protocol, with the protocol's official Swift library.
///
/// This is the only file that knows about that library. The app is the protocol's client itself and
/// calls the server's tools directly. No language model is involved, so nothing a server says is
/// ever read as an instruction. See docs/task-manager-mcp.md.
nonisolated struct MCPConnector: TaskManagerConnector {
    /// How long to wait for a connection, and for each answer.
    var patience: Duration = .seconds(30)
    /// The longest answer that is read. A server that sends more is cut off.
    var longestAnswer = 1 << 20

    func connect(to address: ServerAddress, token: String?) async throws(ServerFailure) -> any TaskManagerSession {
        let origin = address.origin
        let transport = HTTPClientTransport(
            endpoint: address.url,
            configuration: Self.configuration(patience: patience),
            maximumMessageLength: longestAnswer,
            // The app only ever asks and is answered. It keeps no line open for the server to speak first.
            opensStandaloneStream: false,
            requestModifier: { request in
                // The library already drops the header when a redirect leaves the server. This is the same
                // rule a second time, where it can be read: the token goes to the address it was entered for.
                guard let token, !token.isEmpty, let url = request.url, Self.origin(of: url) == origin else { return }
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        )
        let client = Client(
            name: "GotIt",
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            configuration: Client.Configuration(
                // The app answers no questions from a server, so a tool that asks one simply fails.
                multiRoundTrip: .init(isEnabled: false),
                connectTimeout: patience,
                requestTimeout: RequestTimeout(patience)
            )
        )
        do {
            let server = try await client.connect(transport: transport)
            return Session(client: client, serverName: server.serverInfo.map { "\($0.name) \($0.version)" })
        } catch {
            await client.disconnect()
            throw Self.failure(from: error)
        }
    }

    /// A connection that leaves nothing behind on the device: no cookies, no cached answers, no remembered
    /// passwords. App Transport Security is left as the system ships it, so the connection is TLS 1.2 or
    /// later to a server whose certificate the device trusts, or there is no connection.
    static func configuration(patience: Duration) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.timeoutIntervalForRequest = TimeInterval(patience.components.seconds)
        configuration.timeoutIntervalForResource = TimeInterval(patience.components.seconds) * 2
        // Says so at once when there is no network, instead of waiting for one.
        configuration.waitsForConnectivity = false
        // One request is made at a time. The library asks for more room than the system's usual six.
        configuration.httpMaximumConnectionsPerHost = 8
        return configuration
    }

    private static func origin(of url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host() else { return nil }
        return "https://\(host.lowercased())\(url.port.map { ":\($0)" } ?? "")"
    }

    private struct Session: TaskManagerSession {
        let client: Client
        let serverName: String?

        func tools() async throws(ServerFailure) -> [RemoteTool] {
            do {
                var tools: [RemoteTool] = []
                var cursor: String?
                // A server may give its tools a page at a time. Ten pages is far more than any has.
                for _ in 0..<10 {
                    let page = try await client.listTools(cursor: cursor)
                    tools += page.tools.map {
                        RemoteTool(
                            name: $0.name,
                            summary: $0.description ?? $0.title ?? "",
                            inputSchema: JSONValue($0.inputSchema)
                        )
                    }
                    cursor = page.nextCursor
                    if cursor == nil { break }
                }
                return tools
            } catch {
                throw MCPConnector.failure(from: error)
            }
        }

        func call(_ call: ToolCall) async throws(ServerFailure) -> ToolReply {
            do {
                let result = try await client.callTool(name: call.tool, arguments: call.arguments.mapValues(\.value))
                return ToolReply(
                    texts: result.content.compactMap(\.textValue),
                    structured: result.structuredContent.map(JSONValue.init),
                    isError: result.isError
                )
            } catch {
                throw MCPConnector.failure(from: error)
            }
        }

        func close() async {
            await client.disconnect()
        }
    }
}

// MARK: - What went wrong

extension MCPConnector {
    /// Sorts the library's errors by what they mean for a task that was being sent: whether it certainly
    /// did not arrive, or may have.
    static func failure(from error: any Error) -> ServerFailure {
        if let failure = error as? ServerFailure { return failure }
        if error is RequestTimeoutError || error is CancellationError {
            return .noAnswer("The server took too long to answer.")
        }
        guard let error = error as? MCPError else {
            return (error as? URLError).map(failure) ?? .noAnswer(error.localizedDescription)
        }
        switch error {
        case .transportError(let status as HTTPStatusError):
            return failure(status: status.statusCode, retryAfter: status.value(forHeader: "Retry-After"))
        case .transportError(let error as URLError):
            return failure(from: error)
        case .transportError(let underlying):
            return .noAnswer(underlying.localizedDescription)
        case .methodNotFound, .invalidParams, .invalidRequest, .parseError, .serverError, .headerMismatch,
            .unsupportedProtocolVersion, .missingRequiredClientCapabilities, .resourceNotFound, .urlElicitationRequired:
            // The server read the request and answered that it would not carry it out.
            return .refused(error.errorDescription ?? "The server refused the request.")
        default:
            // The connection dropped, or the answer could not be read. The request may have been carried out.
            return .noAnswer(error.errorDescription ?? "The connection to the server was lost.")
        }
    }

    /// What an answer that is only a status code means.
    static func failure(status: Int, retryAfter: String?) -> ServerFailure {
        switch status {
        case 401, 403:
            return .unauthorized
        case 429:
            return .busy(retryAfter: retryAfter.flatMap(TimeInterval.init))
        case 400, 404, 405, 406, 410, 415:
            return .refused("There is no task manager server at that address. Check the address, including the part after the last slash.")
        case 413:
            return .refused("The server said the task is too large.")
        default:
            // 408 and the 500s: something between here and the task manager gave up part way.
            return .noAnswer("The server had a problem (\(status)).")
        }
    }

    /// What a failed connection means: whether the request can have reached the server.
    static func failure(from error: URLError) -> ServerFailure {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cancelled, .badServerResponse, .cannotParseResponse,
            .cannotDecodeContentData, .cannotDecodeRawData, .zeroByteResource, .dataLengthExceedsMaximum:
            // These can happen after the server has the request.
            return .noAnswer(error.localizedDescription)
        default:
            // No network, no such host, nothing listening, or a certificate the device does not trust:
            // all of them before a word of the request was sent.
            return .unreachable(error.localizedDescription)
        }
    }
}

// MARK: - JSON

extension JSONValue {
    nonisolated init(_ value: Value) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .int(let value): self = .number(Double(value))
        case .double(let value): self = .number(value)
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(values.map(JSONValue.init))
        case .object(let members): self = .object(members.mapValues(JSONValue.init))
        // Anything a later version of the library adds is something this app does not send or read.
        @unknown default: self = .null
        }
    }

    nonisolated var value: Value {
        switch self {
        case .null: .null
        case .bool(let value): .bool(value)
        case .number(let value): Int(exactly: value).map(Value.int) ?? .double(value)
        case .string(let value): .string(value)
        case .array(let values): .array(values.map(\.value))
        case .object(let members): .object(members.mapValues(\.value))
        }
    }
}
