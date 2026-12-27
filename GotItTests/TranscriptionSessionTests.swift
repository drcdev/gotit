import Foundation
import Synchronization
import Testing
@testable import GotIt

@Suite(.timeLimit(.minutes(1)))
struct TranscriptionSessionTests {
    private let audio = FakeAudioSource()

    private func makeSession(_ engine: FakeEngine) -> TranscriptionSession {
        TranscriptionSession(
            audio: audio,
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            retryDelay: .milliseconds(1)
        ) { _ in engine }
    }

    @Test func listensThenSettlesTheLastWordsWhenSwitchedOff() async throws {
        let engine = FakeEngine(.speak([
            .init(volatile: "hello"),
            .init(finalized: "Hello there.", volatile: "how are"),
        ]))
        let session = makeSession(engine)

        session.start()
        #expect(session.isOn)
        try await eventually { session.phase == .listening && session.transcript.volatileText == "how are" }

        session.stop()
        #expect(!session.isOn)
        try await eventually { session.phase == .idle }
        #expect(session.transcript.plainText == "Hello there. how are")
        #expect(audio.startCount == 1)
        #expect(!audio.isCapturing)
        #expect(engine.unloadCount == 1, "the model is released once transcription is off")
    }

    @Test func recoversWhenTheModelFails() async throws {
        let session = makeSession(FakeEngine(.fail, .speak([.init(finalized: "Back again.")])))

        session.start()
        try await eventually { session.transcript.plainText == "Back again." }

        #expect(session.phase == .listening)
        #expect(session.isOn)
        #expect(audio.startCount == 2)
    }

    @Test func restartsWhenTheModelStopsByItself() async throws {
        let session = makeSession(FakeEngine(.end, .speak([.init(finalized: "Still here.")])))

        session.start()
        try await eventually { session.transcript.plainText == "Still here." }

        #expect(session.phase == .listening)
    }

    @Test func pausesForAnInterruptionAndPicksUpInANewParagraph() async throws {
        let session = makeSession(FakeEngine(.speak([.init(finalized: "Before the call.")])))

        session.start()
        try await eventually { session.phase == .listening && !session.transcript.isEmpty }

        audio.send(.interruptionBegan)
        try await eventually { session.phase == .paused }
        #expect(session.isOn)
        #expect(!audio.isCapturing)

        audio.send(.interruptionEnded(shouldResume: true))
        try await eventually { session.transcript.paragraphs.count == 2 }
        #expect(session.phase == .listening)
        #expect(audio.startCount == 2)
    }

    @Test func staysPausedUntilTheAppReturnsWhenToldNotToResume() async throws {
        let session = makeSession(FakeEngine(.speak([])))

        session.start()
        try await eventually { session.phase == .listening }
        audio.send(.interruptionBegan)
        try await eventually { session.phase == .paused }

        audio.send(.interruptionEnded(shouldResume: false))
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.phase == .paused)

        session.resumeIfPaused()
        try await eventually { session.phase == .listening }
    }

    @Test func switchingOffWhilePausedGoesIdle() async throws {
        let session = makeSession(FakeEngine(.speak([])))

        session.start()
        try await eventually { session.phase == .listening }
        audio.send(.interruptionBegan)
        try await eventually { session.phase == .paused }

        session.stop()
        try await eventually { session.phase == .idle }
        #expect(!session.isOn)
    }

    @Test func rebuildsCaptureWhenTheAudioHardwareChanges() async throws {
        let session = makeSession(FakeEngine(.speak([.init(finalized: "On the speaker.")])))

        session.start()
        try await eventually { session.phase == .listening && !session.transcript.isEmpty }

        audio.send(.needsRestart)
        try await eventually { audio.startCount == 2 && session.phase == .listening }
        #expect(session.isOn)
    }

    @Test func failsWithoutRetryingWhenTheMicrophoneIsDenied() async throws {
        audio.permissionGranted = false
        let session = makeSession(FakeEngine(.speak([])))

        session.start()
        try await eventually { session.phase == .failed(TranscriptionError.microphoneDenied.localizedDescription) }

        #expect(!session.isOn)
        #expect(audio.startCount == 0)
    }

    @Test func givesUpWhenEveryAttemptFailsImmediately() async throws {
        let session = makeSession(FakeEngine(.fail))

        session.start()
        try await eventually { if case .failed = session.phase { true } else { false } }

        #expect(!session.isOn)
        #expect(audio.startCount == 5)
        #expect(!audio.isCapturing)
    }

    @Test func canBeSwitchedBackOnWhileStillFinishing() async throws {
        let session = makeSession(FakeEngine(.speak([.init(finalized: "One.")])))

        session.start()
        try await eventually { session.phase == .listening && !session.transcript.isEmpty }

        session.stop()
        session.start()
        try await eventually { session.phase == .listening && audio.startCount == 2 }
        #expect(session.isOn)
    }

    @Test func movesOffAnEngineThisDeviceCannotRun() async throws {
        let session = TranscriptionSession(audio: audio, defaults: UserDefaults(suiteName: UUID().uuidString)!) { id in
            FakeEngine(available: id == .appleDictation, .speak([]))
        }
        #expect(session.engineID == .appleSpeech)

        await session.refreshAvailability()

        #expect(session.engineID == .appleDictation)
        #expect(session.unavailableEngines.contains(.appleSpeech))
    }
}

// MARK: - Fakes

private func eventually(
    _ condition: () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Condition was not met in time", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

private final class FakeAudioSource: AudioSource {
    var onEvent: ((AudioSourceEvent) -> Void)?
    var permissionGranted = true
    private(set) var startCount = 0
    private var continuation: AsyncStream<AudioChunk>.Continuation?

    var isCapturing: Bool { continuation != nil }

    func requestPermission() async -> Bool { permissionGranted }

    func start() throws -> AsyncStream<AudioChunk> {
        stop()
        startCount += 1
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        self.continuation = continuation
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }

    func send(_ event: AudioSourceEvent) {
        onEvent?(event)
    }
}

/// Plays one scripted behaviour per listening attempt, repeating the last one.
private nonisolated final class FakeEngine: TranscriptionEngine {
    enum Behaviour {
        /// Reports the updates, then finishes when the audio ends.
        case speak([TranscriptionUpdate])
        /// Throws straight away.
        case fail
        /// Finishes straight away without an error.
        case end
    }

    struct Failure: Error {}

    private let available: Bool
    private let script: Mutex<[Behaviour]>
    private let unloads = Mutex(0)

    var unloadCount: Int { unloads.withLock { $0 } }

    init(available: Bool = true, _ script: Behaviour...) {
        self.available = available
        self.script = Mutex(script)
    }

    func isAvailable() async -> Bool { available }

    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {}

    func unload() async {
        unloads.withLock { $0 += 1 }
    }

    func transcribe(_ audio: AsyncStream<AudioChunk>) -> AsyncThrowingStream<TranscriptionUpdate, any Error> {
        let behaviour = script.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        return AsyncThrowingStream { continuation in
            switch behaviour {
            case .fail:
                continuation.finish(throwing: Failure())
            case .end:
                continuation.finish()
            case .speak(let updates):
                updates.forEach { continuation.yield($0) }
                let task = Task {
                    for await _ in audio {}
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}
