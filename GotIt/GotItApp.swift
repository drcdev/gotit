import SwiftData
import SwiftUI

@main
struct GotItApp: App {
    @State private var transcription = GotItApp.makeTranscriptionSession()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(transcription)
        }
        .modelContainer(for: Item.self)
    }

    private static func makeTranscriptionSession() -> TranscriptionSession {
        #if DEBUG
        // UI tests run against a canned script instead of the microphone.
        if ProcessInfo.processInfo.arguments.contains("-scriptedTranscription") {
            return .scripted()
        }
        #endif
        return TranscriptionSession(audio: MicrophoneCapture())
    }
}
