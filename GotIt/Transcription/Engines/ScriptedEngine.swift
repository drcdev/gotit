#if DEBUG
import AVFAudio
import Foundation

/// Stand-ins that let previews and UI tests exercise the transcription screen
/// without a microphone or a speech model.
nonisolated struct ScriptedEngine: TranscriptionEngine {
    /// Something to do, so that the task list has something to find.
    static let taskSentence = "Remind me to send the report to Dana by Friday."

    var sentences = [
        "The quick brown fox jumps over the lazy dog.",
        "Speech arrives a word at a time and settles once the sentence is complete.",
        ScriptedEngine.taskSentence,
        "This script repeats for as long as transcription stays on.",
    ]
    var wordInterval: Duration = .milliseconds(120)

    func isAvailable() async -> Bool { true }

    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {}

    func transcribe(_ audio: AsyncStream<AudioChunk>) -> AsyncThrowingStream<TranscriptionUpdate, any Error> {
        AsyncThrowingStream { continuation in
            let speaking = Task {
                while !Task.isCancelled {
                    for sentence in sentences {
                        var spoken: [Substring] = []
                        for word in sentence.split(separator: " ") {
                            try? await Task.sleep(for: wordInterval)
                            if Task.isCancelled { return }
                            spoken.append(word)
                            continuation.yield(TranscriptionUpdate(volatile: spoken.joined(separator: " ")))
                        }
                        continuation.yield(TranscriptionUpdate(finalized: sentence))
                    }
                }
            }
            let listening = Task {
                for await _ in audio {}
                speaking.cancel()
                await speaking.value
                continuation.finish()
            }
            continuation.onTermination = { _ in
                speaking.cancel()
                listening.cancel()
            }
        }
    }
}

/// An audio source that produces no audio and always has permission.
final class SilentAudioSource: AudioSource {
    var onEvent: ((AudioSourceEvent) -> Void)?
    private var continuation: AsyncStream<AudioChunk>.Continuation?

    func requestPermission() async -> Bool { true }

    func start() throws -> AsyncStream<AudioChunk> {
        stop()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        self.continuation = continuation
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }
}

extension TranscriptionSession {
    /// A session that plays a canned script instead of listening.
    /// - Parameter audio: Where it pretends to listen. The script is spoken whatever this captures.
    static func scripted(store: TranscriptStore, audio: any AudioSource = SilentAudioSource()) -> TranscriptionSession {
        TranscriptionSession(
            audio: audio,
            store: store,
            defaults: UserDefaults(suiteName: "scripted")!
        ) { _ in
            ScriptedEngine()
        }
    }
}

extension TranscriptStore {
    /// A store that starts empty and is thrown away with the system's temporary files.
    static func temporary() -> TranscriptStore {
        TranscriptStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    }
}
#endif
