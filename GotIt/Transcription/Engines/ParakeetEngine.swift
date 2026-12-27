@preconcurrency import AVFAudio
import FluidAudio
import Foundation

/// NVIDIA's Parakeet Unified 0.6B speech model, run on-device with Core ML through FluidAudio.
///
/// The model is downloaded once (about 1.1 GB) and from then on works offline;
/// audio never leaves the device. It only ever appends to its transcript, so
/// unlike Apple's models it does not go back and correct earlier words.
nonisolated struct ParakeetEngine: TranscriptionEngine {
    /// Loading the model takes seconds, so one copy is shared by every run until `unload()`.
    private static let model = ParakeetModel()

    /// Where the downloaded model is kept.
    var modelsDirectory = URL.applicationSupportDirectory.appending(path: "SpeechModels", directoryHint: .isDirectory)

    func isAvailable() async -> Bool { true }

    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try await Self.model.loaded(from: modelsDirectory, onProgress: onProgress)
    }

    func unload() async {
        await Self.model.unload()
    }

    func transcribe(_ audio: AsyncStream<AudioChunk>) -> AsyncThrowingStream<TranscriptionUpdate, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let manager = try await Self.model.loaded(from: modelsDirectory) { _ in }
                    try await manager.reset()
                    var splitter = CumulativeTranscriptSplitter()
                    for await chunk in audio {
                        try await manager.appendAudio(chunk.buffer)
                        try await manager.processBufferedAudio()
                        if let update = splitter.update(await manager.getPartialTranscript()) {
                            continuation.yield(update)
                        }
                    }
                    try Task.checkCancellation()
                    continuation.yield(splitter.finish(try await manager.finish()))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private actor ParakeetModel {
    private var loading: Task<StreamingUnifiedAsrManager, any Error>?

    func loaded(
        from directory: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> StreamingUnifiedAsrManager {
        if let loading { return try await loading.value }
        let task = Task {
            // The model can always be downloaded again, so keep it out of device backups.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var directory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)

            let manager = StreamingUnifiedAsrManager(
                // 0.56 s of audio per step plus 0.56 s of look-ahead: text trails speech
                // by about 1.1 s. The model's most accurate setting trails by 2.1 s.
                config: UnifiedConfig(chunkFrames: 7, rightFrames: 7),
                // FluidAudio's smaller int8 encoder fails to load on some iPhone chips.
                encoderPrecision: .fp16
            )
            try await manager.loadModels(to: directory) { onProgress($0.fractionCompleted) }
            return manager
        }
        loading = task
        do {
            return try await task.value
        } catch {
            // Let the next attempt start from scratch rather than replaying this failure.
            loading = nil
            throw error
        }
    }

    func unload() async {
        let manager = try? await loading?.value
        loading = nil
        await manager?.cleanup()
    }
}
