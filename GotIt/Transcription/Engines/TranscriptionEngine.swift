import AVFAudio
import Foundation

/// A buffer of captured microphone audio in the hardware's native format.
///
/// The buffer is a private copy that is never mutated after creation, which is
/// what makes handing it across concurrency domains safe.
nonisolated struct AudioChunk: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    /// Seconds of audio that were lost immediately before this buffer.
    var missedBefore: TimeInterval = 0

    var duration: TimeInterval {
        Double(buffer.frameLength) / buffer.format.sampleRate
    }
}

/// An on-device speech-to-text model that can follow a live audio stream.
nonisolated protocol TranscriptionEngine: Sendable {
    /// Whether this device can run the engine at all.
    func isAvailable() async -> Bool

    /// Makes sure the model is on the device, downloading it if needed.
    /// `onProgress` receives a completed fraction in 0...1 while a download runs.
    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws

    /// Transcribes `audio` until it ends, then finalizes outstanding text and finishes.
    /// Ending iteration early cancels the work.
    func transcribe(_ audio: AsyncStream<AudioChunk>) -> AsyncThrowingStream<TranscriptionUpdate, any Error>
}

nonisolated enum TranscriptionError: LocalizedError, Equatable {
    case microphoneDenied
    case engineUnsupported
    case noAudioInput
    case stoppedUnexpectedly

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "Microphone access is off. Turn it on for GotIt in Settings."
        case .engineUnsupported:
            "This speech model isn't supported on this device."
        case .noAudioInput:
            "No microphone is available."
        case .stoppedUnexpectedly:
            "Transcription stopped unexpectedly."
        }
    }

    /// Errors that retrying cannot fix.
    var isPermanent: Bool {
        self == .microphoneDenied || self == .engineUnsupported
    }
}
