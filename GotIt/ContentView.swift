import SwiftData
import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            Tab("Transcribe", systemImage: "waveform") {
                NavigationStack {
                    TranscriptionView()
                }
            }
            Tab("Transcripts", systemImage: "doc.text") {
                NavigationStack {
                    SavedTranscriptsView()
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

#if DEBUG
#Preview {
    let store = TranscriptStore.temporary()
    ContentView()
        .modelContainer(for: Item.self, inMemory: true)
        .environment(TranscriptionSession.scripted(store: store))
        .environment(TranscriptLibrary(store: store))
}
#endif
