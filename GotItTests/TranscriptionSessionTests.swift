import Foundation
import Synchronization
import Testing
@testable import GotIt

@Suite(.timeLimit(.minutes(1)))
struct TranscriptionSessionTests {
    private let audio = FakeAudioSource()

    private func makeSession(_ engine: FakeEngine, store: TranscriptStore? = nil) -> TranscriptionSession {
        TranscriptionSession(
            audio: audio,
            store: store,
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
        #expect(session.engineID == .appleSpeechAccurate, "the unhurried model is the default")

        await session.refreshAvailability()

        #expect(session.engineID == .appleDictation)
        #expect(session.unavailableEngines.contains(.appleSpeechAccurate))
    }

    // MARK: Missed audio

    @Test func notesWhereAudioWasMissed() async throws {
        let session = makeSession(FakeEngine(.speak([
            .init(finalized: "Before the gap."),
            .init(volatile: "after", missedAudio: 7.5),
            .init(finalized: "After the gap.", missedAudio: 4.5),
        ])))

        session.start()
        try await eventually { session.transcript.paragraphs.count == 3 }

        #expect(session.missedAudio == 12)
        #expect(session.transcript.paragraphs.map(\.text) == [
            "Before the gap.", "[About 12 seconds of audio missed]", "After the gap.",
        ])
        #expect(session.transcript.paragraphs.map(\.isNote) == [false, true, false])
    }

    @Test func notesAudioMissedAfterTheLastWords() async throws {
        let session = makeSession(FakeEngine(.speak([
            .init(finalized: "Last words."),
            .init(missedAudio: 90),
        ])))

        session.start()
        try await eventually { session.missedAudio == 90 }
        session.stop()
        try await eventually { session.phase == .idle }

        #expect(session.transcript.plainText == "Last words.\n\n[About 1 minute, 30 seconds of audio missed]")
    }

    @Test func countsButDoesNotNoteASplitSecond() async throws {
        let session = makeSession(FakeEngine(.speak([
            .init(finalized: "One.", missedAudio: 0.2),
            .init(finalized: "Two."),
        ])))

        session.start()
        try await eventually { session.transcript.plainText == "One. Two." }

        #expect(session.missedAudio == 0.2)
    }

    // MARK: Saving

    @Test func savesSettledTextAsItArrives() async throws {
        let store = TranscriptStore.temporary()
        let session = makeSession(FakeEngine(.speak([
            .init(finalized: "Saved at once.", volatile: "not yet"),
        ])), store: store)
        #expect(session.savedFile == nil, "a transcript has no file until it has words")

        session.start()
        try await eventually { session.savedFile != nil }
        let saved = try #require(try store.all().first)
        #expect(saved.url == session.savedFile)
        #expect(try store.text(of: saved) == "Saved at once.")

        session.stop()
        try await eventually { session.phase == .idle }
        #expect(try store.text(of: saved) == "Saved at once. not yet")
        #expect(session.saveFailure == nil)
    }

    @Test func aNewTranscriptGetsAFileOfItsOwn() async throws {
        let store = TranscriptStore.temporary()
        let session = makeSession(FakeEngine(.speak([.init(finalized: "First.")]), .speak([.init(finalized: "Second.")])), store: store)

        session.start()
        try await eventually { session.transcript.plainText == "First." }
        session.stop()
        try await eventually { session.phase == .idle }

        session.startNewTranscript()
        #expect(session.transcript.isEmpty)
        #expect(session.savedFile == nil)

        session.start()
        try await eventually { session.transcript.plainText == "Second." }

        let texts = try store.all().map { try store.text(of: $0) }
        #expect(texts.sorted() == ["First.", "Second."])
    }

    @Test func switchingOffAndOnContinuesTheSameFile() async throws {
        let store = TranscriptStore.temporary()
        let session = makeSession(FakeEngine(.speak([.init(finalized: "First.")]), .speak([.init(finalized: "Second.")])), store: store)

        session.start()
        try await eventually { session.transcript.plainText == "First." }
        session.stop()
        try await eventually { session.phase == .idle }
        session.start()
        try await eventually { session.transcript.paragraphs.count == 2 }

        let saved = try store.all()
        #expect(saved.count == 1)
        #expect(try store.text(of: #require(saved.first)) == "First.\n\nSecond.")
    }

    @Test func forgettingTheCurrentFileStartsAfresh() async throws {
        let store = TranscriptStore.temporary()
        let session = makeSession(FakeEngine(.speak([.init(finalized: "Doomed.")])), store: store)

        session.start()
        try await eventually { session.savedFile != nil }
        let file = try #require(session.savedFile)

        session.forget(URL(filePath: "/somewhere/else.txt"))
        #expect(session.savedFile == file)

        session.forget(file)
        #expect(session.savedFile == nil)
        #expect(session.transcript.isEmpty)
    }

    @Test func reportsWhenTheTranscriptCannotBeSaved() async throws {
        // A file where the folder should be makes every save fail.
        let blocked = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: blocked)
        let session = makeSession(FakeEngine(.speak([.init(finalized: "Unsaved.")])), store: TranscriptStore(directory: blocked))

        session.start()
        try await eventually { session.saveFailure != nil }

        #expect(session.transcript.plainText == "Unsaved.", "the text stays on screen")
        #expect(session.savedFile == nil)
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

    init(available: Bool = true, _ script: Behaviour...) {
        self.available = available
        self.script = Mutex(script)
    }

    func isAvailable() async -> Bool { available }

    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {}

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
