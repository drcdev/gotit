import Foundation
import Observation

/// A task manager the app has been connected to, and what the person chose when connecting it.
nonisolated struct TaskManagerConnection: Hashable, Codable, Sendable {
    /// The task managers the app knows how to talk to. A new one is a case here and a profile for it.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case mindwtr
        /// Any server that speaks the Model Context Protocol, through a mapping chosen by hand.
        case other

        var name: String {
            switch self {
            case .mindwtr: "Mindwtr"
            case .other: "Another Server"
            }
        }
    }

    var kind: Kind
    var address: ServerAddress
    /// What the server called itself when it was connected, such as "mindwtr-mcp 1.1.17".
    var serverName: String?
    /// Which tool adds a task and how, for a server of the `other` kind.
    var mapping: ToolMapping?
    /// Whether an access token was entered. The token itself is in the keychain and never here.
    var usesToken = false
    /// Whether a task is sent as soon as it is reviewed, or waits to be sent with the rest.
    var sendsWhenReviewed = true
    /// Whether the words a task came from, and when they were said, are sent with it.
    var includesQuote = true

    /// What to call it on screen.
    var name: String {
        kind == .other ? address.host : kind.name
    }

    /// How this task manager is asked to take a task. Nil when a mapping is still to be chosen.
    var profile: (any TaskManagerProfile)? {
        switch kind {
        case .mindwtr: MindwtrProfile()
        case .other: mapping.map { MappedToolProfile(mapping: $0) }
        }
    }
}

/// Remembers which task manager reviewed tasks go to.
///
/// The address and the choices are kept with the app's other settings. The access token is kept
/// apart, in the keychain, filed under the address it was entered for. Looking it up for any other
/// address finds nothing, so a token cannot be sent to a server it was not meant for, even if the
/// saved address were changed behind the app's back.
@Observable
final class TaskManagerSettings {
    private(set) var connection: TaskManagerConnection?
    /// Goes up every time anything about the connection is saved, the token included. Connecting again
    /// to the same server with a new token leaves `connection` as it was, and this still changes.
    private(set) var changes = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let secrets: any SecretStore
    private static let key = "taskManager.connection"

    init(defaults: UserDefaults = .standard, secrets: any SecretStore = KeychainSecretStore()) {
        self.defaults = defaults
        self.secrets = secrets
        connection = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(TaskManagerConnection.self, from: $0) }
    }

    /// Starts sending to `connection`, in place of any task manager connected before.
    ///
    /// - Parameter token: The access token for its address, or nil for a server that asks for none.
    func connect(_ connection: TaskManagerConnection, token: String?) throws(SecretStoreError) {
        var connection = connection
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        connection.usesToken = !token.isEmpty
        // The token of whatever was connected before goes first, whether or not it is the same server.
        if let old = self.connection { try secrets.forget(named: old.address.origin) }
        if token.isEmpty {
            try secrets.forget(named: connection.address.origin)
        } else {
            try secrets.keep(token, named: connection.address.origin)
        }
        store(connection)
    }

    /// Forgets the task manager and its token. Tasks already sent stay where they are.
    func disconnect() throws(SecretStoreError) {
        guard let connection else { return }
        try secrets.forget(named: connection.address.origin)
        store(nil)
    }

    /// The access token for the connected task manager. Nil when it uses none.
    func token() throws(SecretStoreError) -> String? {
        guard let connection, connection.usesToken else { return nil }
        guard let token = try secrets.secret(named: connection.address.origin) else {
            // It was kept on another device, or the keychain was reset. It is never carried between devices.
            throw .failed("The access token isn't on this device. Disconnect the task manager and connect it again.")
        }
        return token
    }

    func setSendsWhenReviewed(_ sends: Bool) {
        guard var connection, connection.sendsWhenReviewed != sends else { return }
        connection.sendsWhenReviewed = sends
        store(connection)
    }

    func setIncludesQuote(_ includes: Bool) {
        guard var connection, connection.includesQuote != includes else { return }
        connection.includesQuote = includes
        store(connection)
    }

    private func store(_ connection: TaskManagerConnection?) {
        self.connection = connection
        changes += 1
        if let connection, let data = try? JSONEncoder().encode(connection) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }
}
