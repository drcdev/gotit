import SwiftData
import SwiftUI

/// Connects a task manager for reviewed tasks to be sent to, and says exactly what is sent.
struct TaskManagerSettingsView: View {
    @Environment(TaskManagerSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let connection = settings.connection {
                    ConnectedTaskManager(connection: connection)
                } else {
                    TaskManagerSetup()
                }
            }
            .navigationTitle("Task Manager")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Connecting

private struct TaskManagerSetup: View {
    @Environment(TaskManagerSettings.self) private var settings
    @Environment(\.taskManagerConnector) private var connector

    @State private var kind = TaskManagerConnection.Kind.mindwtr
    @State private var address = ""
    @State private var token = ""
    @State private var isChecking = false
    @State private var problem: String?
    /// What a server of another kind offers, once it has answered, for choosing how to add a task.
    @State private var found: Found?
    @State private var mapping: ToolMapping?

    private struct Found {
        var address: ServerAddress
        var serverName: String?
        var tools: [RemoteTool]
    }

    var body: some View {
        Section {
            Picker("Send Tasks To", selection: $kind) {
                ForEach(TaskManagerConnection.Kind.allCases, id: \.self) { kind in
                    Text(kind.name).tag(kind)
                }
            }
            TextField("Address", text: $address, prompt: Text(verbatim: "https://example.com/mcp"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("taskManager.address")
            SecureField("Access Token", text: $token)
                .accessibilityIdentifier("taskManager.token")
        } footer: {
            Text("""
                GotIt only connects over an encrypted (https) connection. The token is kept in this \
                device's keychain and is sent to this address and nowhere else.
                """)
        }
        .onChange(of: kind) { startOver() }
        .onChange(of: address) { startOver() }
        .onChange(of: token) { startOver() }

        if let found {
            ToolChoice(tools: found.tools, mapping: $mapping)
        }

        Section {
            Button(found == nil ? "Connect" : "Use This Server") {
                Task { await found == nil ? connect() : use() }
            }
            .disabled(isChecking || address.trimmingCharacters(in: .whitespaces).isEmpty || (found != nil && mapping == nil))
            .accessibilityIdentifier("taskManager.connect")
            if isChecking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Asking the server…")
                }
                .foregroundStyle(.secondary)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("taskManager.problem")
            }
        } footer: {
            if kind == .mindwtr {
                Text("""
                    Mindwtr's server is its mindwtr-mcp helper, run with --http and an access token, behind \
                    something that gives it an https address. Run it with --write=inbox and it can take new \
                    tasks and do nothing else. [How to set it up](https://docs.mindwtr.app/power-users/mcp)
                    """)
            } else {
                Text("""
                    Any server that speaks the Model Context Protocol and takes an access token, or none. \
                    Once it answers, you choose which of its tools adds a task.
                    """)
            }
        }
    }

    private func startOver() {
        problem = nil
        found = nil
        mapping = nil
    }

    /// Asks the server what it offers, and for Mindwtr, starts sending to it if it is what it should be.
    private func connect() async {
        problem = nil
        let parsed: ServerAddress
        do {
            parsed = try ServerAddress(address)
        } catch {
            problem = switch error {
            case .notAnAddress: "That isn't a web address."
            case .notEncrypted: "The address has to start with https://, so that tasks and the token are encrypted on the way."
            case .hasCredentials: "Leave the user name and password out of the address. The token goes in the field below it."
            }
            return
        }
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .mindwtr, secret.isEmpty {
            problem = "Mindwtr's server always asks for an access token."
            return
        }

        isChecking = true
        defer { isChecking = false }
        let serverName: String?
        let tools: [RemoteTool]
        do throws(ServerFailure) {
            let session = try await connector.connect(to: parsed, token: secret.isEmpty ? nil : secret)
            serverName = session.serverName
            do throws(ServerFailure) {
                tools = try await session.tools()
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        } catch {
            problem = switch error {
            case .unreachable(let why): "Couldn't reach the server. \(why)"
            case .unauthorized: "The server didn't accept that access token."
            case .busy: "The server is turning requests away for now. Try again in a minute."
            case .refused(let why): why
            case .noAnswer(let why): "The server didn't answer. \(why)"
            }
            return
        }

        switch kind {
        case .mindwtr:
            guard tools.contains(where: { $0.name == MindwtrProfile.addTool }) else {
                problem = "A server answered at that address, but it has no tool for adding a Mindwtr task."
                return
            }
            save(TaskManagerConnection(kind: .mindwtr, address: parsed, serverName: serverName))
        case .other:
            guard !tools.isEmpty else {
                problem = "The server answered, but it offers no tools."
                return
            }
            mapping = ToolMapping.suggestion(from: tools)
            found = Found(address: parsed, serverName: serverName, tools: tools)
        }
    }

    private func use() async {
        guard let found, let mapping else { return }
        save(TaskManagerConnection(kind: .other, address: found.address, serverName: found.serverName, mapping: mapping))
    }

    private func save(_ connection: TaskManagerConnection) {
        do {
            try settings.connect(connection, token: token)
            token = ""
        } catch {
            problem = switch error {
            case .locked: "The keychain is locked. Unlock the device and try again."
            case .failed(let why): "The token couldn't be kept in the keychain. \(why)"
            }
        }
    }
}

/// Chooses which of a server's tools adds a task, and which of its arguments takes what.
private struct ToolChoice: View {
    let tools: [RemoteTool]
    @Binding var mapping: ToolMapping?

    private var tool: RemoteTool? {
        tools.first { $0.name == mapping?.tool }
    }

    var body: some View {
        Section {
            Picker("Tool", selection: toolName) {
                Text("Choose").tag(String?.none)
                ForEach(tools.sorted { $0.name < $1.name }, id: \.name) { tool in
                    Text(verbatim: tool.name).tag(String?.some(tool.name))
                }
            }
            if let tool, !tool.summary.isEmpty {
                // The server's own words, shown as they are.
                Text(verbatim: tool.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
        } header: {
            Text("Adding a Task")
        } footer: {
            Text("The tool on this server that adds one task.")
        }

        if let tool, let chosen = mapping {
            let arguments = tool.argumentNames.sorted()
            Section {
                Picker("Title", selection: binding(\.title, in: chosen)) {
                    ForEach(arguments, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                field("Notes", \.notes, chosen, arguments)
                field("Due Date", \.due, chosen, arguments)
                field("Start Date", \.start, chosen, arguments)
                field("Assigned To", \.assignee, chosen, arguments)
            } header: {
                Text("Where Each Part Goes")
            } footer: {
                Text("A part with nowhere of its own is written into the notes. With no notes either, it isn't sent.")
            }
        }
    }

    private var toolName: Binding<String?> {
        Binding {
            mapping?.tool
        } set: { name in
            guard let tool = tools.first(where: { $0.name == name }) else {
                mapping = nil
                return
            }
            // A tool with nowhere obvious for the title starts with its first argument, to be corrected.
            mapping = ToolMapping.suggestion(for: tool)
                ?? tool.argumentNames.sorted().first.map { ToolMapping(tool: tool.name, title: $0) }
        }
    }

    private func field(
        _ label: LocalizedStringKey, _ path: WritableKeyPath<ToolMapping, String?>, _ chosen: ToolMapping, _ arguments: [String]
    ) -> some View {
        Picker(label, selection: binding(path, in: chosen)) {
            Text("None").tag(String?.none)
            ForEach(arguments, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<ToolMapping, Value>, in chosen: ToolMapping) -> Binding<Value> {
        Binding {
            chosen[keyPath: path]
        } set: { value in
            var changed = chosen
            changed[keyPath: path] = value
            mapping = changed
        }
    }
}

// MARK: - Connected

private struct ConnectedTaskManager: View {
    let connection: TaskManagerConnection

    @Environment(TaskManagerSettings.self) private var settings
    @Environment(TaskSendingCoordinator.self) private var sending
    @State private var isConfirmingDisconnect = false
    @State private var problem: String?

    var body: some View {
        Section {
            LabeledContent("Sending To", value: connection.name)
            LabeledContent("Server", value: connection.address.host)
            if let serverName = connection.serverName {
                LabeledContent("Answers As") { Text(verbatim: serverName) }
            }
            if let mapping = connection.mapping {
                LabeledContent("Tool") { Text(verbatim: mapping.tool) }
            }
        } footer: {
            Text(connection.usesToken
                ? "Connected over https. The access token is in this device's keychain."
                : "Connected over https, with no access token.")
        }
        .accessibilityIdentifier("taskManager.connected")

        Section {
            Toggle("Send When Reviewed", isOn: Binding {
                connection.sendsWhenReviewed
            } set: { sends in
                settings.setSendsWhenReviewed(sends)
                sending.tasksChanged()
            })
        } footer: {
            Text(connection.sendsWhenReviewed
                ? "A task is sent to \(connection.name) as soon as you mark it reviewed."
                : "Reviewed tasks wait until you tap Send on the Tasks tab.")
        }

        Section {
            Toggle("Include What Was Said", isOn: Binding {
                connection.includesQuote
            } set: { includes in
                settings.setIncludesQuote(includes)
            })
        } header: {
            Text("What Is Sent")
        } footer: {
            Text("""
                Each reviewed task is sent with its title, who it is assigned to, and its start and due dates. \
                \(connection.includesQuote
                    ? "The sentence it came from, and when that was heard, go in its notes."
                    : "The sentence it came from stays on this device.") \
                Nothing else leaves this device: no audio, no transcripts, and no task you haven't reviewed.
                """)
        }

        Section {
            Button("Disconnect", role: .destructive) { isConfirmingDisconnect = true }
                .confirmationDialog("Disconnect \(connection.name)?", isPresented: $isConfirmingDisconnect) {
                    Button("Disconnect", role: .destructive) { disconnect() }
                }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        } footer: {
            Text("Forgets the address and deletes the access token from this device. Tasks already sent stay in \(connection.name).")
        }
    }

    private func disconnect() {
        do {
            try settings.disconnect()
        } catch {
            problem = switch error {
            case .locked: "The keychain is locked. Unlock the device and try again."
            case .failed(let why): "The token couldn't be deleted. \(why)"
            }
        }
    }
}

#if DEBUG
#Preview("Not connected") {
    let tasks = TaskStore.open(inMemoryOnly: true)
    let settings = TaskManagerSettings.temporary()
    TaskManagerSettingsView()
        .environment(settings)
        .environment(TaskSendingCoordinator.preview(container: tasks.container, settings: settings))
        .environment(\.taskManagerConnector, ScriptedConnector())
}
#endif
