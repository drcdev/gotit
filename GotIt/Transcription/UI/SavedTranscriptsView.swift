import SwiftUI

/// The transcripts saved on this device, newest first.
struct SavedTranscriptsView: View {
    @Environment(TranscriptLibrary.self) private var library
    @Environment(TranscriptionSession.self) private var session

    var body: some View {
        @Bindable var library = library

        List {
            ForEach(library.transcripts) { transcript in
                NavigationLink(value: transcript) {
                    SavedTranscriptRow(
                        transcript: transcript,
                        isBeingWritten: session.isOn && transcript.url == session.savedFile
                    )
                }
            }
            .onDelete { offsets in
                delete(offsets.map { library.transcripts[$0] })
            }
        }
        .overlay {
            if library.transcripts.isEmpty {
                ContentUnavailableView(
                    "No saved transcripts",
                    systemImage: "doc.text",
                    description: Text("Whatever you transcribe is saved here as you go.")
                )
            }
        }
        .navigationTitle("Transcripts")
        .navigationDestination(for: SavedTranscript.self) { transcript in
            SavedTranscriptView(transcript: transcript, delete: { delete([transcript]) })
        }
        .toolbar {
            EditButton()
                .disabled(library.transcripts.isEmpty)
        }
        .task { await library.reload() }
        .refreshable { await library.reload() }
        // A transcript gets its file when its first words settle.
        .onChange(of: session.savedFile) {
            Task { await library.reload() }
        }
        .alert("Something went wrong", isPresented: .constant(library.problem != nil)) {
            Button("OK") { library.problem = nil }
        } message: {
            Text(library.problem ?? "")
        }
    }

    private func delete(_ transcripts: [SavedTranscript]) {
        // The session has to let go of a file before it is removed.
        transcripts.forEach { session.forget($0.url) }
        library.delete(transcripts)
    }
}

private struct SavedTranscriptRow: View {
    let transcript: SavedTranscript
    let isBeingWritten: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(transcript.started, format: .dateTime.day().month().year().hour().minute())
                    .font(.headline)
                Text(transcript.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if isBeingWritten {
                Spacer()
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative)
                    .accessibilityLabel("Transcribing now")
            }
        }
    }
}

/// One saved transcript, to read.
struct SavedTranscriptView: View {
    let transcript: SavedTranscript
    let delete: () -> Void

    @Environment(TranscriptLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var paragraphs: [String] = []
    @State private var loadFailure: String?
    @State private var confirmingDelete = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(paragraphs.indices, id: \.self) { index in
                    Text(paragraphs[index])
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .transcriptBody()
        }
        .overlay {
            if let loadFailure {
                ContentUnavailableView(
                    "Couldn't open this transcript",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadFailure)
                )
            }
        }
        .navigationTitle(Text(transcript.started, format: .dateTime.day().month().hour().minute()))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Delete", systemImage: "trash", role: .destructive) {
                confirmingDelete = true
            }
            .confirmationDialog("Delete this transcript?", isPresented: $confirmingDelete) {
                Button("Delete Transcript", role: .destructive) {
                    delete()
                    dismiss()
                }
            } message: {
                Text("This can't be undone.")
            }
        }
        .task {
            do {
                paragraphs = try await library.paragraphs(of: transcript)
            } catch {
                loadFailure = error.localizedDescription
            }
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        SavedTranscriptsView()
    }
    .environment(TranscriptLibrary(store: .temporary()))
    .environment(TranscriptionSession.scripted(store: .temporary()))
}
#endif
