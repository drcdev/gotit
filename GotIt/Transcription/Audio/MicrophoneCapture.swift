import AVFAudio
import Foundation
import Synchronization

/// Captures the device microphone with `AVAudioEngine`.
final class MicrophoneCapture: AudioSource {
    var onEvent: ((AudioSourceEvent) -> Void)?

    /// Roughly a minute of audio. If a consumer stalls for longer, the oldest audio
    /// is dropped and reported as missed.
    private static let maxBufferedChunks = 600

    private var engine = AVAudioEngine()
    private var continuation: AsyncStream<AudioChunk>.Continuation?
    private var observers: [any NSObjectProtocol] = []

    init() {
        observeAudioSystem()
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() throws -> AsyncStream<AudioChunk> {
        stop()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw TranscriptionError.noAudioInput
        }

        let (stream, continuation) = AsyncStream.makeStream(
            of: AudioChunk.self,
            bufferingPolicy: .bufferingNewest(Self.maxBufferedChunks)
        )
        // 100 ms is the smallest tap the system supports, and keeps latency low.
        let frames = AVAudioFrameCount(format.sampleRate / 10)
        try Self.installTap(on: input, frames: frames, format: format, continuation)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            continuation.finish()
            throw error
        }
        self.continuation = continuation
        return stream
    }

    func stop() {
        guard let continuation else { return }
        self.continuation = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        continuation.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The tap runs on an audio thread, so its closure must not inherit this class's main-actor isolation.
    nonisolated private static func installTap(
        on node: AVAudioNode,
        frames: AVAudioFrameCount,
        format: AVAudioFormat,
        _ continuation: AsyncStream<AudioChunk>.Continuation
    ) throws {
        // The iOS 27 SDK marks this method as refined for Swift but ships no
        // Swift wrapper for it, hence the underscored name and placeholder argument.
        let gaps = CaptureGaps()
        try node.__installTap(onBus: 0, bufferSize: frames, format: format, error: ()) { buffer, time in
            // The engine reuses its buffer, so take a copy before leaving the callback.
            guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
            var chunk = AudioChunk(buffer: copy)
            chunk.missedBefore = gaps.missed(before: chunk, recordedAt: time)
            if let dropped = continuation.yieldReturningDropped(chunk) {
                gaps.lost(dropped)
            }
        }
    }

    /// Works out how much audio is missing ahead of each captured buffer.
    nonisolated private final class CaptureGaps: Sendable {
        private let state = Mutex(State())

        private struct State {
            var detector = CaptureGapDetector()
            var carried: TimeInterval = 0
        }

        /// The audio missing before `chunk`: any break in capture, plus anything discarded since the last buffer.
        func missed(before chunk: AudioChunk, recordedAt time: AVAudioTime) -> TimeInterval {
            state.withLock { state in
                defer { state.carried = 0 }
                guard time.isHostTimeValid else { return state.carried }
                let start = AVAudioTime.seconds(forHostTime: time.hostTime)
                return state.carried + state.detector.gap(beforeBufferAt: start, lasting: chunk.duration)
            }
        }

        /// Records a buffer that the full queue discarded, so that the next buffer can report it.
        func lost(_ chunk: AudioChunk) {
            state.withLock { $0.carried += chunk.duration + chunk.missedBefore }
        }
    }

    private func observeAudioSystem() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        // The system took the microphone away: a call, Siri, another app.
        observers.append(center.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: .main
        ) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            guard context?.source == .system else { return }
            MainActor.assumeIsolated { self?.onEvent?(.interruptionBegan) }
        })

        observers.append(center.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: .main
        ) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let shouldResume = context?.recommendation == .shouldResume
            MainActor.assumeIsolated { self?.onEvent?(.interruptionEnded(shouldResume: shouldResume)) }
        })

        // The engine stops itself when the input hardware changes format.
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, source == ObjectIdentifier(self.engine), self.continuation != nil else { return }
                self.onEvent?(.needsRestart)
            }
        })

        // After the media server restarts, every audio object has to be rebuilt.
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let wasCapturing = self.continuation != nil
                self.engine = AVAudioEngine()
                if wasCapturing { self.onEvent?(.needsRestart) }
            }
        })
    }
}
