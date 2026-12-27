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
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

#if DEBUG
#Preview {
    ContentView()
        .modelContainer(for: Item.self, inMemory: true)
        .environment(TranscriptionSession.scripted())
}
#endif
