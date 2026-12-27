import SwiftData
import SwiftUI

/// The task list: what was picked out of transcripts, plus anything added by hand.
struct TasksView: View {
    @Environment(\.modelContext) private var context
    @Environment(TaskExtractionCoordinator.self) private var extraction
    @Environment(TranscriptionSession.self) private var session
    @Environment(\.taskStoreProblem) private var storeProblem
    @Query private var tasks: [TaskItem]

    @State private var editing: TaskItem?
    @State private var isAdding = false
    /// A task to delete once the sheet showing it has gone, so that nothing is left reading it.
    @State private var doomed: TaskItem?

    var body: some View {
        // Most recent first, by when each came up rather than when it happened to be read.
        let ordered = tasks.sorted { $0.arose > $1.arose }
        let open = ordered.filter { !$0.isDone }
        let done = ordered.filter(\.isDone)

        List {
            if !open.isEmpty {
                Section("To Do") { rows(open) }
            }
            if !done.isEmpty {
                Section("Done") { rows(done) }
            }
        }
        .overlay {
            if tasks.isEmpty {
                ContentUnavailableView(
                    "No tasks yet",
                    systemImage: "checklist",
                    description: Text("Things to do that come up while you transcribe are listed here.")
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            ExtractionNotice(
                status: extraction.status,
                unreadBytes: extraction.unreadBytes,
                skippedPassages: extraction.skippedPassages,
                isTranscribing: session.isTranscribing,
                storeProblem: storeProblem
            )
        }
        .navigationTitle("Tasks")
        .toolbar {
            Button("Add Task", systemImage: "plus") { isAdding = true }
        }
        .sheet(item: $editing, onDismiss: deleteDoomed) { task in
            TaskEditor(task: task) { doomed = task }
        }
        .sheet(isPresented: $isAdding) {
            TaskEditor(task: nil)
        }
    }

    private func rows(_ tasks: [TaskItem]) -> some View {
        ForEach(tasks) { task in
            TaskRow(task: task) {
                editing = task
            } toggle: {
                toggle(task)
            }
            .swipeActions(edge: .leading) {
                Button(task.isDone ? "Not Done" : "Done", systemImage: task.isDone ? "circle" : "checkmark") {
                    toggle(task)
                }
                .tint(.green)
            }
        }
        .onDelete { offsets in
            offsets.map { tasks[$0] }.forEach(context.delete)
            try? context.save()
        }
    }

    private func toggle(_ task: TaskItem) {
        task.isDone.toggle()
        try? context.save()
    }

    private func deleteDoomed() {
        guard let doomed else { return }
        self.doomed = nil
        context.delete(doomed)
        try? context.save()
    }
}

private struct TaskRow: View {
    let task: TaskItem
    let edit: () -> Void
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(action: toggle) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.isDone ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .accessibilityLabel(task.isDone ? "Mark as not done" : "Mark as done")
            // Says which task, for someone who hears the buttons one at a time.
            .accessibilityValue(task.title)

            Button(action: edit) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title)
                        .strikethrough(task.isDone)
                        .foregroundStyle(task.isDone ? .secondary : .primary)
                        .multilineTextAlignment(.leading)
                    TaskFacts(task: task)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .accessibilityHint("Opens the task to edit")
        }
        // Two buttons in one row only work separately when neither takes the whole row.
        .buttonStyle(.plain)
    }
}

/// Who a task is for and when: on one line where they fit, and one under another where they do not.
private struct TaskFacts: View {
    let task: TaskItem

    var body: some View {
        if !task.assignee.isEmpty || task.dueDate != nil || task.startDate != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { facts }
                VStack(alignment: .leading, spacing: 2) { facts }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var facts: some View {
        let isLate = !task.isDone && (task.dueDate.map { $0 < Calendar.current.startOfDay(for: .now) } ?? false)

        if !task.assignee.isEmpty {
            fact(task.assignee, symbol: "person")
                .accessibilityLabel("Assigned to \(task.assignee)")
        }
        if let start = task.startDate {
            fact("Starts \(TaskDay.name(start))", symbol: "arrow.right.circle")
        }
        if let due = task.dueDate {
            // Late is said with a different symbol and in words, not by colour alone.
            fact("Due \(TaskDay.name(due))", symbol: isLate ? "exclamationmark.circle" : "calendar")
                .foregroundStyle(isLate ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .accessibilityLabel(isLate ? "Overdue, due \(TaskDay.name(due))" : "Due \(TaskDay.name(due))")
        }
    }

    private func fact(_ text: String, symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

nonisolated enum TaskDay {
    /// A day as it reads in a list: "today", "tomorrow", "Friday" for the days just ahead, then "Fri, Mar 6".
    static func name(_ day: Date, calendar: Calendar = .current, today: Date = .now) -> String {
        let from = calendar.startOfDay(for: today)
        switch calendar.dateComponents([.day], from: from, to: calendar.startOfDay(for: day)).day ?? 0 {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...6: return day.formatted(.dateTime.weekday(.wide))
        default:
            let sameYear = calendar.isDate(day, equalTo: today, toGranularity: .year)
            return day.formatted(sameYear
                ? .dateTime.weekday(.abbreviated).day().month(.abbreviated)
                : .dateTime.day().month(.abbreviated).year())
        }
    }
}

/// Says what the search for tasks is doing, when that is worth knowing.
private struct ExtractionNotice: View {
    let status: TaskExtractionCoordinator.Status
    let unreadBytes: Int
    let skippedPassages: Int
    let isTranscribing: Bool
    let storeProblem: String?

    /// How many passed-over passages the notice about them has been dismissed for.
    @AppStorage("tasks.skippedPassagesSeen") private var skippedSeen = 0

    /// Speech runs at roughly 900 bytes of text a minute.
    private var unreadMinutes: Int { unreadBytes / 900 }

    var body: some View {
        let lines = self.lines
        if !lines.isEmpty {
            VStack(spacing: 6) {
                ForEach(lines, id: \.text) { line in
                    Label {
                        Text(line.text)
                    } icon: {
                        if line.isWorking {
                            ProgressView()
                        } else {
                            Image(systemName: line.symbol)
                        }
                    }
                    .foregroundStyle(line.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                if skippedPassages > skippedSeen {
                    Button("OK") { skippedSeen = skippedPassages }
                        .accessibilityLabel("Dismiss the note about passages that couldn't be read")
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("tasks.status")
        }
    }

    private struct Line {
        var text: String
        var symbol = "info.circle"
        var isWorking = false
        var isProblem = false
    }

    private var lines: [Line] {
        var lines: [Line] = []
        if let storeProblem {
            lines.append(Line(
                text: "Tasks can't be saved right now, so this list will be lost when the app closes. \(storeProblem)",
                symbol: "externaldrive.badge.exclamationmark",
                isProblem: true
            ))
        }
        let waiting = unreadMinutes >= 2 ? " About \(unreadMinutes) minutes of transcript are waiting." : ""
        switch status {
        case .upToDate:
            break
        case .waitingForMore:
            if isTranscribing {
                lines.append(Line(text: "Listening for things to do.", symbol: "ear"))
            }
        case .reading:
            lines.append(Line(text: "Looking for tasks in what was said…" + waiting, isWorking: true))
        case .holding(.modelUnavailable(let reason)):
            lines.append(Line(
                text: "Not looking for tasks. \(reason) Transcripts are still saved, and will be read when it's back.",
                symbol: "pause.circle"
            ))
        case .holding(.modelUnsupported(let reason)):
            lines.append(Line(
                text: "Tasks aren't found automatically here. \(reason) You can still add them yourself.",
                symbol: "info.circle"
            ))
        case .holding(.modelBusy):
            lines.append(Line(
                text: "The language model is busy, which is usual while GotIt is in the background. "
                    + "Tasks will catch up." + waiting,
                symbol: "hourglass"
            ))
        case .holding(.deviceHot):
            lines.append(Line(
                text: "Looking for tasks is paused while the device cools down. Transcription comes first." + waiting,
                symbol: "thermometer.medium"
            ))
        case .holding(.trouble(let message)):
            lines.append(Line(
                text: "Couldn't look for tasks. Trying again shortly. \(message)" + waiting, symbol: "arrow.clockwise"
            ))
        }
        // Passages passed over since the note about them was last dismissed.
        let skipped = skippedPassages - min(skippedSeen, skippedPassages)
        if skipped > 0 {
            lines.append(Line(
                text: "^[\(skipped) passage](inflect: true) couldn't be read for tasks. The words are still in the transcript.",
                symbol: "text.badge.xmark"
            ))
        }
        return lines
    }
}

#if DEBUG
#Preview {
    let store = TranscriptStore.temporary()
    let session = TranscriptionSession.scripted(store: store)
    let tasks = TaskStore.open(inMemoryOnly: true)
    tasks.container.mainContext.insert(TaskItem(
        title: "Send the report to Dana", assignee: "Me", dueDate: .now + 86_400 * 2,
        quote: "Remind me to send the report to Dana by Friday."
    ))
    tasks.container.mainContext.insert(TaskItem(title: "Book the staging environment", assignee: "Priya", isDone: true))
    return NavigationStack {
        TasksView()
    }
    .modelContainer(tasks.container)
    .environment(session)
    .environment(TaskExtractionCoordinator(
        live: session, transcripts: store, container: tasks.container, extractor: ScriptedExtractor()
    ))
}
#endif
