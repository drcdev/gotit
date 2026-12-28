import SwiftData
import SwiftUI

/// The task list: what was picked out of transcripts, plus anything added by hand.
///
/// A task starts under To Review. Once someone has marked it reviewed it can be sent to a task manager,
/// and the list says how far each one has got.
struct TasksView: View {
    @Environment(\.modelContext) private var context
    @Environment(TaskExtractionCoordinator.self) private var extraction
    @Environment(TaskSendingCoordinator.self) private var sending
    @Environment(TaskManagerSettings.self) private var taskManager
    @Environment(TranscriptionSession.self) private var session
    @Environment(\.taskStoreProblem) private var storeProblem
    @Query private var tasks: [TaskItem]

    @State private var editing: TaskItem?
    @State private var isAdding = false
    @State private var isShowingTaskManager = false
    /// A task to delete once the sheet showing it has gone, so that nothing is left reading it.
    @State private var doomed: TaskItem?

    var body: some View {
        // Most recent first, by when each came up rather than when it happened to be read.
        let ordered = tasks.sorted { $0.arose > $1.arose }
        let open = ordered.filter { !$0.isDone }
        let toReview = open.filter { $0.stage == .toReview }
        let reviewed = open.filter { $0.stage == .reviewed }
        let sent = open.filter { $0.stage == .sent }
        let done = ordered.filter(\.isDone)

        List {
            if !toReview.isEmpty {
                Section("To Review") { rows(toReview) }
            }
            if !reviewed.isEmpty {
                Section("Reviewed") { rows(reviewed) }
            }
            if !sent.isEmpty {
                Section("Sent") { rows(sent) }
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
            VStack(spacing: 0) {
                SendingNotice(
                    status: sending.status,
                    connection: taskManager.connection,
                    // Tasks that would go if nothing were in the way.
                    waiting: reviewed.count { $0.sendProblem == nil && $0.sendStartedAt == nil },
                    retry: sending.retry,
                    sendNow: sending.sendNow,
                    connect: { isShowingTaskManager = true }
                )
                ExtractionNotice(
                    status: extraction.status,
                    unreadBytes: extraction.unreadBytes,
                    skippedPassages: extraction.skippedPassages,
                    isTranscribing: session.isTranscribing,
                    storeProblem: storeProblem
                )
            }
        }
        .navigationTitle("Tasks")
        .toolbar {
            Button("Task Manager", systemImage: "paperplane") { isShowingTaskManager = true }
            Button("Add Task", systemImage: "plus") { isAdding = true }
        }
        .sheet(isPresented: $isShowingTaskManager) {
            TaskManagerSettingsView()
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
            TaskRow(task: task, delivery: delivery(of: task)) {
                editing = task
            } toggle: {
                toggle(task)
            }
            .swipeActions(edge: .leading) {
                if !task.isDone, task.stage == .toReview {
                    Button("Reviewed", systemImage: "checkmark.seal") { review(task, true) }
                        .tint(.accentColor)
                } else if !task.isDone, task.stage == .reviewed, sending.sendingID != task.persistentModelID {
                    Button("Not Reviewed", systemImage: "arrow.uturn.backward") { review(task, false) }
                        .tint(.gray)
                }
                Button(task.isDone ? "Not Done" : "Done", systemImage: task.isDone ? "circle" : "checkmark") {
                    toggle(task)
                }
                .tint(.green)
            }
        }
        .onDelete { offsets in
            offsets.map { tasks[$0] }.forEach(context.delete)
            try? context.save()
            sending.tasksChanged()
        }
    }

    private func toggle(_ task: TaskItem) {
        task.isDone.toggle()
        try? context.save()
        sending.tasksChanged()
    }

    /// Marks a task as checked by a person, which is what lets it be sent, or takes that back.
    private func review(_ task: TaskItem, _ isReviewed: Bool) {
        task.reviewedAt = isReviewed ? .now : nil
        task.sendProblem = nil
        try? context.save()
        sending.tasksChanged()
    }

    /// What to say about a task's way to the task manager. Nothing, until it has been reviewed.
    private func delivery(of task: TaskItem) -> Delivery? {
        switch task.stage {
        case .toReview:
            return nil
        case .sent:
            return .sent(to: task.sentTo)
        case .reviewed:
            // A task ticked off before it went is not sent, so there is nothing to say about sending it.
            if task.isDone { return nil }
            let name = taskManager.connection?.name
            if sending.sendingID == task.persistentModelID { return .sending(to: name) }
            if let problem = task.sendProblem { return .notSent(problem) }
            if task.sendStartedAt != nil { return .inDoubt }
            return name == nil ? .reviewed : .waiting
        }
    }

    private func deleteDoomed() {
        guard let doomed else { return }
        self.doomed = nil
        context.delete(doomed)
        try? context.save()
        sending.tasksChanged()
    }
}

/// How far a reviewed task has got on its way to the task manager.
private enum Delivery: Equatable {
    /// Reviewed, with no task manager connected to send it to.
    case reviewed
    case waiting
    case sending(to: String?)
    /// The task manager would not take it, for the reason given.
    case notSent(String)
    /// It was sent and no answer came back.
    case inDoubt
    case sent(to: String?)

    var text: String {
        switch self {
        case .reviewed: "Reviewed"
        case .waiting: "Waiting to send"
        case .sending(let name): "Sending to \(name ?? "the task manager")…"
        case .notSent(let why): "Not sent. \(why)"
        case .inDoubt: "May not have arrived"
        case .sent(let name): "Sent to \(name ?? "the task manager")"
        }
    }

    var symbol: String {
        switch self {
        case .reviewed: "checkmark.seal"
        case .waiting: "clock"
        case .sending: "arrow.up.circle"
        case .notSent: "exclamationmark.triangle"
        case .inDoubt: "questionmark.circle"
        case .sent: "paperplane"
        }
    }

    var isProblem: Bool {
        switch self {
        case .notSent, .inDoubt: true
        default: false
        }
    }
}

private struct TaskRow: View {
    let task: TaskItem
    let delivery: Delivery?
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
                    if let delivery {
                        // A problem is said with a different symbol and in words, not by colour alone.
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: delivery.symbol)
                                .imageScale(.small)
                                .accessibilityHidden(true)
                            Text(verbatim: delivery.text)
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)
                        }
                        .font(.subheadline)
                        .foregroundStyle(delivery.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .accessibilityElement(children: .combine)
                    }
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

/// Says what is happening to reviewed tasks on their way to the task manager, when that is worth knowing,
/// and offers what can be done about it.
private struct SendingNotice: View {
    let status: TaskSendingCoordinator.Status
    let connection: TaskManagerConnection?
    /// How many reviewed tasks are ready to go.
    let waiting: Int
    let retry: () -> Void
    let sendNow: () -> Void
    let connect: () -> Void

    var body: some View {
        if let notice {
            VStack(spacing: 6) {
                Label {
                    // Part of this can be the task manager's own words, so it is shown as text and nothing more.
                    Text(verbatim: notice.text)
                } icon: {
                    if notice.isWorking {
                        ProgressView()
                    } else {
                        Image(systemName: notice.symbol)
                    }
                }
                .foregroundStyle(notice.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                if let action = notice.action {
                    Button(action.title, action: action.perform)
                        .accessibilityIdentifier("tasks.sending.action")
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(.bar)
            .accessibilityIdentifier("tasks.sending")
        }
    }

    private struct Notice {
        var text: String
        var symbol = "paperplane"
        var isWorking = false
        var isProblem = false
        var action: (title: String, perform: () -> Void)?
    }

    private var notice: Notice? {
        guard let connection else {
            // Reviewing is worth doing without a task manager. The note only says where reviewed tasks could go.
            guard waiting > 0 else { return nil }
            return Notice(
                text: "Reviewed tasks stay on this device until a task manager is connected.",
                action: ("Connect a Task Manager", connect)
            )
        }
        let name = connection.name
        switch status {
        case .sending:
            return Notice(text: "Sending to \(name)…", isWorking: true)
        case .waiting(let why):
            return Notice(
                text: "Couldn't reach \(name). Reviewed tasks are kept and will be tried again shortly. \(why)",
                symbol: "arrow.clockwise", action: ("Try Now", retry)
            )
        case .stopped(.unauthorized):
            return Notice(
                text: "\(name) didn't accept the access token, so reviewed tasks are waiting. "
                    + "Disconnect it and connect again with the right token.",
                symbol: "key.slash", isProblem: true, action: ("Open Task Manager", connect)
            )
        case .stopped(.setup(let why)):
            return Notice(
                text: "Tasks can't be sent to \(name) yet. \(why)",
                symbol: "exclamationmark.triangle", isProblem: true, action: ("Try Again", retry)
            )
        case .stopped(.locked):
            return Notice(text: "Reviewed tasks will be sent to \(name) once this device is unlocked.", symbol: "lock")
        case .idle:
            guard waiting > 0, !connection.sendsWhenReviewed else { return nil }
            return Notice(
                text: waiting == 1 ? "1 reviewed task is ready to send." : "\(waiting) reviewed tasks are ready to send.",
                action: ("Send to \(name)", sendNow)
            )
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
    tasks.container.mainContext.insert(TaskItem(title: "Call the venue", assignee: "Me", reviewedAt: .now))
    let taskManager = TaskManagerSettings.temporary()
    return NavigationStack {
        TasksView()
    }
    .modelContainer(tasks.container)
    .environment(session)
    .environment(TaskExtractionCoordinator(
        live: session, transcripts: store, container: tasks.container, extractor: ScriptedExtractor()
    ))
    .environment(taskManager)
    .environment(TaskSendingCoordinator.preview(container: tasks.container, settings: taskManager))
    .environment(\.taskManagerConnector, ScriptedConnector())
}
#endif
