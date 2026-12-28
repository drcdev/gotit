import SwiftData
import SwiftUI

struct ContentView: View {
    private enum Screen {
        case transcribe
        case tasks
        case transcripts
    }

    @Environment(TaskExtractionCoordinator.self) private var extraction
    @Environment(TaskSendingCoordinator.self) private var sending
    @Environment(\.scenePhase) private var scenePhase
    @Query(filter: #Predicate<TaskItem> { !$0.isDone }) private var openTasks: [TaskItem]
    /// When the task list was last looked at, so that the tab can count what has been found since.
    /// Until it has been looked at, everything found counts.
    @AppStorage("tasks.lastSeen") private var tasksLastSeen = Date.distantPast.timeIntervalSinceReferenceDate
    @State private var screen = Screen.transcribe

    var body: some View {
        TabView(selection: $screen) {
            Tab("Transcribe", systemImage: "waveform", value: .transcribe) {
                NavigationStack {
                    TranscriptionView()
                }
            }
            Tab("Tasks", systemImage: "checklist", value: .tasks) {
                NavigationStack {
                    TasksView()
                }
            }
            .badge(newTasks)
            Tab("Transcripts", systemImage: "doc.text", value: .transcripts) {
                NavigationStack {
                    SavedTranscriptsView()
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: screen) { markTasksSeen() }
        .onChange(of: openTasks.count) { markTasksSeen() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                extraction.appBecameActive()
                sending.appBecameActive()
            }
        }
    }

    /// How many tasks have been found in transcripts since the list was last on screen.
    private var newTasks: Int {
        guard screen != .tasks else { return 0 }
        let lastSeen = Date(timeIntervalSinceReferenceDate: tasksLastSeen)
        return openTasks.count { $0.transcriptName != nil && $0.createdAt > lastSeen }
    }

    private func markTasksSeen() {
        if screen == .tasks { tasksLastSeen = Date.now.timeIntervalSinceReferenceDate }
    }
}

#if DEBUG
#Preview {
    let store = TranscriptStore.temporary()
    let session = TranscriptionSession.scripted(store: store)
    let tasks = TaskStore.open(inMemoryOnly: true)
    let taskManager = TaskManagerSettings.temporary()
    ContentView()
        .modelContainer(tasks.container)
        .environment(session)
        .environment(TranscriptLibrary(store: store))
        .environment(TaskExtractionCoordinator(
            live: session, transcripts: store, container: tasks.container, extractor: ScriptedExtractor()
        ))
        .environment(taskManager)
        .environment(TaskSendingCoordinator.preview(container: tasks.container, settings: taskManager))
        .environment(\.taskManagerConnector, ScriptedConnector())
}
#endif
