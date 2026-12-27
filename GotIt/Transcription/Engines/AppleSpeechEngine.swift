import AVFAudio
import CoreMedia
import Foundation
import Speech

/// Apple's on-device speech models, driven through `SpeechAnalyzer`.
///
/// Audio never leaves the device. Both modules report volatile results that
/// they later revise and finalize, and neither has a session length limit.
nonisolated struct AppleSpeechEngine: TranscriptionEngine {
    enum Model: Sendable, Equatable {
        /// `SpeechTranscriber`, the long-form conversational model. `fast` trades
        /// some accuracy for lower latency.
        case speech(fast: Bool)
        /// `DictationTranscriber`, the model behind keyboard dictation. Runs on
        /// devices that `SpeechTranscriber` does not support.
        case dictation
    }

    let model: Model

    func isAvailable() async -> Bool {
        await locale() != nil
    }

    func prepare(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let locale = await locale() else { throw TranscriptionError.engineUnsupported }
        let modules: [any SpeechModule] = switch model {
        case .speech(let fast): [Self.speechTranscriber(locale, fast: fast)]
        case .dictation: [Self.dictationTranscriber(locale)]
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }
        let observation = request.progress.observe(\.fractionCompleted) { progress, _ in
            onProgress(progress.fractionCompleted)
        }
        defer { observation.invalidate() }
        try await request.downloadAndInstall()
    }

    func transcribe(_ audio: AsyncStream<AudioChunk>) -> AsyncThrowingStream<TranscriptionUpdate, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let locale = await locale() else { throw TranscriptionError.engineUnsupported }
                    switch model {
                    case .speech(let fast):
                        try await Self.run(Self.speechTranscriber(locale, fast: fast), audio, continuation)
                    case .dictation:
                        try await Self.run(Self.dictationTranscriber(locale), audio, continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Modules

    /// The user's own English variant if they have one, otherwise US English.
    private static var preferredLocales: [Locale] {
        let fallback = Locale(identifier: "en_US")
        return Locale.current.language.languageCode == .english ? [Locale.current, fallback] : [fallback]
    }

    private func locale() async -> Locale? {
        if case .speech = model, !SpeechTranscriber.isAvailable { return nil }
        for candidate in Self.preferredLocales {
            let match = switch model {
            case .speech: await SpeechTranscriber.supportedLocale(equivalentTo: candidate)
            case .dictation: await DictationTranscriber.supportedLocale(equivalentTo: candidate)
            }
            if let match { return match }
        }
        return nil
    }

    private static func speechTranscriber(_ locale: Locale, fast: Bool) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: fast ? [.volatileResults, .fastResults] : [.volatileResults],
            attributeOptions: []
        )
    }

    private static func dictationTranscriber(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
    }

    // MARK: - Analysis

    /// How much converted audio may queue up if the model falls behind real time
    /// (for example under thermal throttling). Beyond this the oldest audio is
    /// dropped, and reported as missed, so that an hours-long session cannot
    /// exhaust memory.
    private static let maxQueuedInputs = 3000

    private static func run<Module: SpeechModule>(
        _ module: Module,
        _ audio: AsyncStream<AudioChunk>,
        _ output: AsyncThrowingStream<TranscriptionUpdate, any Error>.Continuation
    ) async throws where Module.Result: TranscribedText {
        let analyzer = SpeechAnalyzer(
            modules: [module],
            options: .init(priority: .userInitiated, modelRetention: .lingering)
        )
        let (inputs, inputContinuation) = AsyncStream.makeStream(
            of: AnalyzerInput.self,
            bufferingPolicy: .bufferingNewest(maxQueuedInputs)
        )

        let missed = MissedAudioTally()

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Resample microphone audio into the model's format.
            group.addTask {
                defer { inputContinuation.finish() }
                let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
                for await chunk in audio {
                    missed.add(chunk.missedBefore)
                    for input in try converter.convert(chunk.buffer, at: nil) {
                        if let dropped = inputContinuation.yieldReturningDropped(input) {
                            missed.add(dropped.bufferDuration.seconds)
                        }
                    }
                }
                for input in try converter.flush() {
                    if let dropped = inputContinuation.yieldReturningDropped(input) {
                        missed.add(dropped.bufferDuration.seconds)
                    }
                }
            }
            // Analyze until the audio ends, then settle whatever is still volatile.
            group.addTask {
                if let end = try await analyzer.analyzeSequence(inputs) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            }
            // Forward results. The stream ends once the analyzer finishes.
            group.addTask {
                var tail = VolatileTail()
                for try await result in module.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        tail.finalize(result.range)
                        output.yield(TranscriptionUpdate(finalized: text, volatile: tail.text, missedAudio: missed.take()))
                    } else {
                        tail.revise(result.range, with: text)
                        output.yield(TranscriptionUpdate(volatile: tail.text, missedAudio: missed.take()))
                    }
                }
                // Audio lost after the last words still has to be accounted for.
                let unreported = missed.take()
                if unreported > 0 {
                    output.yield(TranscriptionUpdate(volatile: tail.text, missedAudio: unreported))
                }
            }

            do {
                // Unlike `waitForAll`, this surfaces the first failure straight away.
                while try await group.next() != nil {}
                try Task.checkCancellation()
            } catch {
                // The stages wait on each other, so one failing or being cancelled
                // has to end the analyzer or the rest would wait forever.
                group.cancelAll()
                inputContinuation.finish()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
    }
}

/// The part of a transcriber module's result that this app reads.
nonisolated protocol TranscribedText: SpeechModuleResult {
    var text: AttributedString { get }
}

extension SpeechTranscriber.Result: TranscribedText {}
extension DictationTranscriber.Result: TranscribedText {}
