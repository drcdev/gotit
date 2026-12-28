import SwiftData
import SwiftUI

/// Changes a task, or makes a new one.
struct TaskEditor: View {
    /// The task being changed, or nil to add one.
    let task: TaskItem?
    /// Called when the task is to be deleted. Whoever shows the editor deletes it once the editor
    /// has gone, because a deleted task must not be read, and a sheet on its way out still reads.
    let onDelete: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(TaskSendingCoordinator.self) private var sending
    @Environment(TaskManagerSettings.self) private var taskManager
    @State private var draft: Draft
    @State private var confirmingDelete = false

    init(task: TaskItem?, onDelete: @escaping () -> Void = {}) {
        self.task = task
        self.onDelete = onDelete
        _draft = State(initialValue: Draft(task))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing", text: $draft.title, axis: .vertical)
                        .accessibilityIdentifier("task.title")
                    LabeledContent("Assigned To") {
                        TextField("Nobody", text: $draft.assignee)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("task.assignee")
                    }
                }
                Section {
                    OptionalDay(title: "Start Date", isSet: $draft.hasStart, day: $draft.start)
                    OptionalDay(title: "Due Date", isSet: $draft.hasDue, day: $draft.due)
                }
                review
                if let task {
                    if !task.quote.isEmpty {
                        Section {
                            Text("“\(task.quote)”")
                                .italic()
                                .textSelection(.enabled)
                                .accessibilityIdentifier("task.quote")
                        } header: {
                            Text("From the Transcript")
                        } footer: {
                            Text("Heard \(task.arose, format: .dateTime.day().month().year().hour().minute()).")
                        }
                    }
                    Section {
                        Toggle("Done", isOn: $draft.isDone)
                    }
                    Section {
                        Button("Delete Task", role: .destructive) { confirmingDelete = true }
                            .confirmationDialog("Delete this task?", isPresented: $confirmingDelete) {
                                Button("Delete Task", role: .destructive) {
                                    onDelete()
                                    dismiss()
                                }
                            }
                    }
                }
            }
            .navigationTitle(task == nil ? "New Task" : "Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(task == nil ? "Add" : "Save") {
                        save()
                        dismiss()
                    }
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    /// Whether the task has been checked by a person, and what has become of it since.
    @ViewBuilder private var review: some View {
        let name = taskManager.connection?.name
        if let task, let sentAt = task.sentAt {
            Section {
                LabeledContent("Sent to \(task.sentTo ?? "the task manager")") {
                    Text(sentAt, format: .dateTime.day().month().hour().minute())
                }
                .accessibilityIdentifier("task.sent")
            } footer: {
                Text("It was sent as it stood then. Changes made here now stay on this device.")
            }
        } else {
            Section {
                Toggle("Reviewed", isOn: $draft.isReviewed)
                    .accessibilityIdentifier("task.reviewed")
                if let task, task.reviewedAt != nil, sending.sendingID != task.persistentModelID {
                    if let problem = task.sendProblem {
                        // The task manager's own words, shown as they are and as nothing more than text.
                        Label {
                            Text(verbatim: "Not sent. \(problem)")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("task.sendProblem")
                    } else if task.sendStartedAt != nil {
                        // It went out and no answer came back, so only the task manager knows whether it arrived.
                        Label(
                            "This was sent and no answer came back, so it may or may not have arrived.",
                            systemImage: "questionmark.circle"
                        )
                        Button("Send It Again") {
                            sending.sendAgain(task)
                            dismiss()
                        }
                        Button("It Arrived") {
                            sending.markSent(task)
                            dismiss()
                        }
                    }
                }
            } footer: {
                if task?.sendProblem != nil {
                    Text("Saving a change sends it again.")
                } else if let task, task.sendStartedAt != nil, sending.isUndecided(task) {
                    Text("Look for it in \(name ?? "the task manager") before sending it again, or it may be added twice.")
                } else if let connection = taskManager.connection {
                    Text(connection.sendsWhenReviewed
                        ? "A reviewed task is sent to \(connection.name). Nothing is sent before that."
                        : "Reviewed tasks are sent to \(connection.name) when you tap Send on the Tasks tab.")
                } else {
                    Text("Turn this on once the task is right. Only reviewed tasks can be sent to a task manager.")
                }
            }
        }
    }

    private func save() {
        let target = task ?? {
            let new = TaskItem(title: "")
            context.insert(new)
            return new
        }()
        let calendar = Calendar.current
        target.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        target.assignee = draft.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        target.startDate = draft.hasStart ? calendar.startOfDay(for: draft.start) : nil
        target.dueDate = draft.hasDue ? calendar.startOfDay(for: draft.due) : nil
        target.isDone = draft.isDone
        if target.sentAt == nil {
            if !draft.isReviewed {
                target.reviewedAt = nil
            } else if target.reviewedAt == nil {
                target.reviewedAt = .now
            }
            // Whatever the task manager objected to may have just been changed, so it is worth another try.
            target.sendProblem = nil
        }
        // Saved now rather than whenever the store next gets round to it, so that a new task is
        // the same task, with the same identity, by the time anyone opens it.
        try? context.save()
        sending.tasksChanged()
    }

    /// The fields as they are being edited. Nothing reaches the task until Save.
    private struct Draft {
        var title = ""
        var assignee = ""
        var hasStart = false
        var start = Date.now
        var hasDue = false
        var due = Date.now
        var isDone = false
        var isReviewed = false

        init(_ task: TaskItem?) {
            guard let task else { return }
            title = task.title
            assignee = task.assignee
            hasStart = task.startDate != nil
            start = task.startDate ?? .now
            hasDue = task.dueDate != nil
            due = task.dueDate ?? .now
            isDone = task.isDone
            isReviewed = task.reviewedAt != nil
        }
    }
}

/// A day that can be left unset: a switch, with the date beside it while it is on.
private struct OptionalDay: View {
    let title: LocalizedStringKey
    @Binding var isSet: Bool
    @Binding var day: Date

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            // At the largest text sizes the three do not fit side by side.
            Toggle(title, isOn: $isSet.animation())
            if isSet {
                DatePicker(title, selection: $day, displayedComponents: .date)
                    .labelsHidden()
            }
        } else {
            HStack {
                Text(title)
                Spacer()
                if isSet {
                    DatePicker(title, selection: $day, displayedComponents: .date)
                        .labelsHidden()
                }
                Toggle(title, isOn: $isSet.animation())
                    .labelsHidden()
            }
        }
    }
}

#if DEBUG
#Preview {
    let tasks = TaskStore.open(inMemoryOnly: true)
    let task = TaskItem(
        title: "Send the report to Dana", assignee: "Me", dueDate: .now + 86_400 * 2,
        quote: "Remind me to send the report to Dana by Friday."
    )
    tasks.container.mainContext.insert(task)
    let taskManager = TaskManagerSettings.temporary()
    return TaskEditor(task: task)
        .modelContainer(tasks.container)
        .environment(taskManager)
        .environment(TaskSendingCoordinator.preview(container: tasks.container, settings: taskManager))
}
#endif
