import Foundation
import Observation

/// The saved transcripts, as the app's screens see them.
@Observable
final class TranscriptLibrary {
    private(set) var transcripts: [SavedTranscript] = []
    /// Why the last attempt to read or delete transcripts failed, until dismissed.
    var problem: String?

    @ObservationIgnored private let store: TranscriptStore

    init(store: TranscriptStore) {
        self.store = store
    }

    /// Reads the list of saved transcripts again.
    func reload() async {
        let store = store
        do {
            transcripts = try await Task.detached { try store.all() }.value
        } catch {
            problem = error.localizedDescription
        }
    }

    /// The paragraphs of a saved transcript.
    func paragraphs(of transcript: SavedTranscript) async throws -> [String] {
        let store = store
        return try await Task.detached {
            try store.text(of: transcript)
                .split(separator: "\n\n", omittingEmptySubsequences: true)
                .map(String.init)
        }.value
    }

    func delete(_ doomed: [SavedTranscript]) {
        for transcript in doomed {
            do {
                try store.delete(transcript)
                transcripts.removeAll { $0.id == transcript.id }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
