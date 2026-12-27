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
        // Saved now rather than whenever the store next gets round to it, so that a new task is
        // the same task, with the same identity, by the time anyone opens it.
        try? context.save()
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

        init(_ task: TaskItem?) {
            guard let task else { return }
            title = task.title
            assignee = task.assignee
            hasStart = task.startDate != nil
            start = task.startDate ?? .now
            hasDue = task.dueDate != nil
            due = task.dueDate ?? .now
            isDone = task.isDone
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
    return TaskEditor(task: task)
        .modelContainer(tasks.container)
}
#endif
