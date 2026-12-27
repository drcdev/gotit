import SwiftData
import SwiftUI

@main
struct GotItApp: App {
    @State private var transcription: TranscriptionSession
    @State private var library: TranscriptLibrary

    init() {
        let store = GotItApp.makeStore()
        _transcription = State(initialValue: GotItApp.makeTranscriptionSession(store: store))
        _library = State(initialValue: TranscriptLibrary(store: store))
        GotItApp.removeRetiredSpeechModel()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(transcription)
                .environment(library)
        }
        .modelContainer(for: Item.self)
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

    private static func makeStore() -> TranscriptStore {
        #if DEBUG
        if isScripted { return .temporary() }
        #endif
        return .standard
    }

    private static func makeTranscriptionSession(store: TranscriptStore) -> TranscriptionSession {
        #if DEBUG
        if isScripted { return .scripted(store: store) }
        #endif
        return TranscriptionSession(audio: MicrophoneCapture(), store: store)
    }

    /// An earlier build could download a 1.1 GB third-party speech model that
    /// the app no longer uses. This frees the space on devices that still have it.
    private static func removeRetiredSpeechModel() {
        let directory = URL.applicationSupportDirectory.appending(path: "SpeechModels", directoryHint: .isDirectory)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
