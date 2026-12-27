import AVFAudio
import Foundation
import Speech
import Testing
@testable import GotIt

/// Runs Apple's real speech models over a recording. The Simulator lists the
/// models but cannot run them, so these only run on a physical device.
@Suite(.disabled(if: isSimulator, "Apple's speech models don't run in the Simulator"), .timeLimit(.minutes(3)))
struct AppleSpeechEngineTests {
    @Test(arguments: [AppleSpeechEngine.Model.speech(fast: true), .speech(fast: false), .dictation])
    func transcribesRecordedSpeech(model: AppleSpeechEngine.Model) async throws {
        let engine = AppleSpeechEngine(model: model)
        try #require(await engine.isAvailable())
        try await engine.prepare { _ in }

        var transcript = Transcript()
        var sawVolatile = false
        for try await update in engine.transcribe(try Self.recording()) {
            sawVolatile = sawVolatile || !update.volatile.isEmpty
            transcript.apply(update)
        }

        let text = transcript.plainText.lowercased()
        #expect(text.contains("quick brown fox"))
        #expect(text.contains("purple elephants"))
        #expect(sawVolatile, "the engine should report text before it is final")
        #expect(transcript.volatileText.isEmpty, "everything should be final once the audio ends")
    }

    /// The bundled recording, delivered in microphone-sized chunks.
    private static func recording() throws -> AsyncStream<AudioChunk> {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "speech-sample", withExtension: "m4a"))
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        while file.framePosition < file.length {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 10)))
            try file.read(into: buffer)
            continuation.yield(AudioChunk(buffer: buffer))
        }
        continuation.finish()
        return stream
    }
}

private final class BundleToken {}

private nonisolated var isSimulator: Bool {
    #if targetEnvironment(simulator)
    true
    #else
    false
    #endif
}
