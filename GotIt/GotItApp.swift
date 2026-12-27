import SwiftData
import SwiftUI

@main
struct GotItApp: App {
    @State private var transcription: TranscriptionSession
    @State private var library: TranscriptLibrary
    @State private var extraction: TaskExtractionCoordinator
    private let tasks: TaskStore

    init() {
        let store = GotItApp.makeStore()
        let session = GotItApp.makeTranscriptionSession(store: store)
        let tasks = TaskStore.open(inMemoryOnly: GotItApp.isScripted || GotItApp.isProbingBackground)
        self.tasks = tasks
        _transcription = State(initialValue: session)
        _library = State(initialValue: TranscriptLibrary(store: store))
        _extraction = State(initialValue: TaskExtractionCoordinator(
            live: session,
            transcripts: store,
            container: tasks.container,
            extractor: GotItApp.makeExtractor()
        ))
        GotItApp.removeRetiredFiles()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(transcription)
                .environment(library)
                .environment(extraction)
                .environment(\.taskStoreProblem, tasks.problem)
                .task {
                    // Unit tests run inside the app. They bring their own coordinators, and this one
                    // reading the device's real transcripts alongside would get in their way.
                    if !GotItApp.isHostingUnitTests { extraction.start() }
                }
        }
        .modelContainer(tasks.container)
    }

    /// UI tests run against a canned script instead of the microphone, and keep
    /// their transcripts apart from real ones.
    private static var isScripted: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-scriptedTranscription")
        #else
        false
        #endif
    }

    private static var isHostingUnitTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil && !isScripted
        #else
        false
        #endif
    }

    /// For measuring on a device how the system treats the language model while the app is in the
    /// background: the microphone is really on, which keeps the app running, the words come from the
    /// script, and every request to the real model is written to a journal.
    private static var isProbingBackground: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-backgroundProbe")
        #else
        false
        #endif
    }

    private static func makeStore() -> TranscriptStore {
        #if DEBUG
        if isScripted || isProbingBackground { return .temporary() }
        #endif
        return .standard
    }

    private static func makeTranscriptionSession(store: TranscriptStore) -> TranscriptionSession {
        #if DEBUG
        if isScripted { return .scripted(store: store) }
        if isProbingBackground { return .scripted(store: store, audio: MicrophoneCapture()) }
        #endif
        return TranscriptionSession(audio: MicrophoneCapture(), store: store)
    }

    private static func makeExtractor() -> any TaskExtractor {
        #if DEBUG
        if isScripted { return ScriptedExtractor() }
        if isProbingBackground {
            return JournalingExtractor(base: FoundationModelExtractor(), journal: JournalingExtractor.standardJournal)
        }
        #endif
        return FoundationModelExtractor()
    }

    /// Removes what earlier builds left behind: a 1.1 GB third-party speech model
    /// the app no longer uses, and the store of a placeholder that tasks replaced.
    private static func removeRetiredFiles() {
        let support = URL.applicationSupportDirectory
        let retired = [support.appending(path: "SpeechModels", directoryHint: .isDirectory)]
            + ["default.store", "default.store-shm", "default.store-wal"].map { support.appending(path: $0) }
        Task.detached(priority: .utility) {
            for file in retired {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
