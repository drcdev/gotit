import Foundation
import Observation

/// Runs live transcription for as long as the user leaves it switched on.
///
/// The session owns the on/off intent and keeps capture and the speech model
/// running through interruptions, audio hardware changes and model errors, so
/// that a session can last indefinitely without the user babysitting it. Text
/// is saved to a file as it settles.
@Observable
final class TranscriptionSession {
    enum Phase: Equatable {
        case idle
        /// Getting the model ready. `progress` is set while a download is running.
        case preparing(progress: Double?)
        case listening
        /// The system took the microphone away. Resumes on its own.
        case paused
        /// Something failed and the session is about to try again.
        case recovering(String)
        /// Switched off, settling the last words.
        case finishing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var transcript = Transcript() {
        didSet { save() }
    }
    /// What the user asked for. The phase says how that is going.
    private(set) var isOn = false
    /// Seconds of audio that never reached the model during this transcript.
    private(set) var missedAudio: TimeInterval = 0
    /// The file this transcript is being saved to, once it has any text.
    private(set) var savedFile: URL?
    /// How much of the transcript is in that file, in bytes. Text is safe once it is counted here.
    private(set) var savedBytes = 0
    /// Why the transcript could not be saved, while that is the case.
    private(set) var saveFailure: String?
    private(set) var unavailableEngines: Set<TranscriptionEngineID> = []

    var engineID: TranscriptionEngineID {
        didSet { defaults.set(engineID.rawValue, forKey: Self.engineDefaultsKey) }
    }

    /// The engine can only be changed between sessions.
    var canChangeEngine: Bool { !isOn && runTask == nil }

    /// Whether more text may still arrive: switched on, or switched off and settling the last words.
    var isTranscribing: Bool { isOn || phase == .finishing }

    @ObservationIgnored private let audio: any AudioSource
    @ObservationIgnored private let store: TranscriptStore?
    @ObservationIgnored private let makeEngine: (TranscriptionEngineID) -> any TranscriptionEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let wake: AsyncStream<Void>
    @ObservationIgnored private let wakeContinuation: AsyncStream<Void>.Continuation

    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var stopDeadline: Task<Void, Never>?
    @ObservationIgnored private var writer: TranscriptFileWriter?
    /// Missed audio that the transcript does not yet have a note for.
    @ObservationIgnored private var unmarkedMissedAudio: TimeInterval = 0
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var restartRequested = false

    private static let engineDefaultsKey = "transcription.engine"
    /// A run that dies sooner than this after starting counts toward giving up.
    private static let quickFailureWindow: Duration = .seconds(10)
    private static let maxQuickFailures = 5
    private static let maxRetryDelay: Duration = .seconds(30)
    /// How long the model gets to settle its last words after the user switches off.
    private static let finishingGrace: Duration = .seconds(5)
    /// Gaps shorter than this are counted but not worth a note in the transcript.
    private static let shortestNotedGap: TimeInterval = 1

    /// - Parameter store: Where to save transcripts. Without one, nothing is saved.
    init(
        audio: any AudioSource,
        store: TranscriptStore? = nil,
        defaults: UserDefaults = .standard,
        retryDelay: Duration = .seconds(1),
        makeEngine: @escaping (TranscriptionEngineID) -> any TranscriptionEngine = { $0.makeEngine() }
    ) {
        self.audio = audio
        self.store = store
        self.defaults = defaults
        self.retryDelay = retryDelay
        self.makeEngine = makeEngine
        engineID = defaults.string(forKey: Self.engineDefaultsKey).flatMap(TranscriptionEngineID.init) ?? .standard
        (wake, wakeContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        audio.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: - Intent

    /// Works out which engines this device supports and moves off an unsupported selection.
    func refreshAvailability() async {
        var unavailable: Set<TranscriptionEngineID> = []
        for id in TranscriptionEngineID.allCases where !(await makeEngine(id).isAvailable()) {
            unavailable.insert(id)
        }
        unavailableEngines = unavailable
        if unavailable.contains(engineID), canChangeEngine,
           let fallback = TranscriptionEngineID.allCases.first(where: { !unavailable.contains($0) }) {
            engineID = fallback
        }
    }

    func toggle() {
        isOn ? stop() : start()
    }

    func start() {
        guard !isOn else { return }
        isOn = true
        interrupted = false
        stopDeadline?.cancel()
        if runTask == nil {
            runTask = Task { await run() }
        }
    }

    func stop() {
        guard isOn else { return }
        isOn = false
        let wasListening = phase == .listening
        phase = .finishing
        if wasListening {
            // Ending the audio lets the model finalize what it has heard, which ends the run.
            audio.stop()
            stopDeadline = Task { [weak self] in
                try? await Task.sleep(for: Self.finishingGrace)
                guard let self, !Task.isCancelled, !self.isOn else { return }
                self.runTask?.cancel()
            }
        } else {
            runTask?.cancel()
        }
    }

    /// Empties the screen so that what is said next starts a transcript, and a file, of its own.
    /// The transcript so far stays saved.
    func startNewTranscript() {
        writer = nil
        savedFile = nil
        savedBytes = 0
        saveFailure = nil
        missedAudio = 0
        unmarkedMissedAudio = 0
        transcript.clear()
    }

    /// Call before deleting a saved transcript, so that the session stops writing to its file.
    func forget(_ file: URL) {
        if file == savedFile { startNewTranscript() }
    }

    /// Call when the app returns to the foreground: an interruption that ended
    /// while the app was in the background may not have been reported.
    func resumeIfPaused() {
        guard isOn, interrupted else { return }
        interrupted = false
        wakeContinuation.yield()
    }

    // MARK: - Run loop

    private func run() async {
        var quickFailures = 0
        var delay = retryDelay
        var failure: String?

        while isOn, !Task.isCancelled {
            if interrupted {
                phase = .paused
                for await _ in wake { break }
                continue
            }
            restartRequested = false

            let started = ContinuousClock.now
            var error: (any Error)?
            do {
                try await transcribeOnce()
            } catch is CancellationError {
                break
            } catch let thrown {
                error = thrown
            }
            audio.stop()
            settle()

            guard isOn, !Task.isCancelled else { break }
            // Capture was stopped on purpose, so go round again without treating it as a failure.
            if error == nil, interrupted || restartRequested { continue }

            let problem = error ?? TranscriptionError.stoppedUnexpectedly
            if ContinuousClock.now - started < Self.quickFailureWindow {
                quickFailures += 1
            } else {
                quickFailures = 0
                delay = retryDelay
            }
            if (problem as? TranscriptionError)?.isPermanent == true || quickFailures >= Self.maxQuickFailures {
                failure = problem.localizedDescription
                break
            }
            phase = .recovering(problem.localizedDescription)
            try? await Task.sleep(for: delay)
            delay = min(delay * 2, Self.maxRetryDelay)
        }

        audio.stop()
        settle()
        stopDeadline?.cancel()
        if let failure {
            isOn = false
            phase = .failed(failure)
        }
        runTask = nil
        if isOn {
            // Switched back on while the previous run was still winding down.
            runTask = Task { await run() }
        } else if failure == nil {
            phase = .idle
        }
    }

    /// One uninterrupted stretch of listening. Returns when the audio ends.
    private func transcribeOnce() async throws {
        guard await audio.requestPermission() else { throw TranscriptionError.microphoneDenied }

        let engine = makeEngine(engineID)
        if phase != .listening { phase = .preparing(progress: nil) }
        try await engine.prepare { [weak self] fraction in
            Task { @MainActor in self?.reportDownload(fraction) }
        }
        try Task.checkCancellation()
        guard isOn, !interrupted else { return }

        let chunks = try audio.start()
        transcript.startNewParagraph()
        phase = .listening
        for try await update in engine.transcribe(chunks) {
            receive(update)
        }
        try Task.checkCancellation()
    }

    private func receive(_ update: TranscriptionUpdate) {
        if update.missedAudio > 0 {
            missedAudio += update.missedAudio
            unmarkedMissedAudio += update.missedAudio
        }
        // The note goes in just ahead of the next settled words, which is about where the gap was.
        if !update.finalized.isEmpty { noteMissedAudio() }
        transcript.apply(update)
    }

    /// Ends a stretch of listening: keeps the model's unsettled words and any gap not yet noted.
    private func settle() {
        transcript.commitVolatile()
        noteMissedAudio()
    }

    private func noteMissedAudio() {
        guard unmarkedMissedAudio >= Self.shortestNotedGap else { return }
        transcript.addNote("[About \(Self.describe(unmarkedMissedAudio)) of audio missed]")
        unmarkedMissedAudio = 0
    }

    /// A length of missed audio in words, such as "12 seconds".
    static func describe(_ missedAudio: TimeInterval) -> String {
        Duration.seconds(Int(missedAudio.rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    // MARK: - Saving

    private func save() {
        guard let store, !transcript.paragraphs.isEmpty else { return }
        do {
            if writer == nil {
                let file = try store.createFile()
                writer = TranscriptFileWriter(url: file)
                savedFile = file
            }
            try writer?.save(transcript)
            if let written = writer?.savedBytes, written != savedBytes { savedBytes = written }
            if saveFailure != nil { saveFailure = nil }
        } catch {
            // The next change to the transcript tries again with everything still unsaved.
            saveFailure = error.localizedDescription
        }
    }

    private func reportDownload(_ fraction: Double) {
        // Once the download is complete the model still has to load, which has no progress to show.
        if case .preparing = phase { phase = .preparing(progress: fraction < 1 ? fraction : nil) }
    }

    private func handle(_ event: AudioSourceEvent) {
        guard isOn else { return }
        switch event {
        case .interruptionBegan:
            interrupted = true
            audio.stop()
        case .interruptionEnded(let shouldResume):
            // Without the system's go-ahead, wait for the app to come forward again.
            if shouldResume { resumeIfPaused() }
        case .needsRestart:
            restartRequested = true
            audio.stop()
        }
    }
}

extension TranscriptionSession: LiveTranscript {}
