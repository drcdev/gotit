import Foundation

/// Things that happen to live audio capture that the session has to react to.
nonisolated enum AudioSourceEvent: Equatable, Sendable {
    /// The system took the microphone away (a call, Siri, another app).
    case interruptionBegan
    /// The interruption is over. `shouldResume` is the system's hint on whether to pick up again.
    case interruptionEnded(shouldResume: Bool)
    /// The audio hardware changed (headphones, Bluetooth) and capture must be rebuilt.
    case needsRestart
}

/// Where a transcription session gets its audio.
protocol AudioSource: AnyObject {
    var onEvent: ((AudioSourceEvent) -> Void)? { get set }

    func requestPermission() async -> Bool

    /// Starts capturing. The returned stream ends when `stop()` is called.
    func start() throws -> AsyncStream<AudioChunk>

    func stop()
}
