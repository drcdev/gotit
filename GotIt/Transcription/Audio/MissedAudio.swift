import Foundation
import Synchronization

/// Adds up audio that was lost on the way to the speech model, until it can be reported.
///
/// Queues between the microphone and the model are bounded so that an
/// hours-long session cannot exhaust memory. This keeps the audio they discard
/// from disappearing without a trace.
nonisolated final class MissedAudioTally: Sendable {
    private let seconds = Mutex<TimeInterval>(0)

    func add(_ amount: TimeInterval) {
        guard amount > 0 else { return }
        seconds.withLock { $0 += amount }
    }

    /// Returns everything added since the last call, and starts again from zero.
    func take() -> TimeInterval {
        seconds.withLock { total in
            defer { total = 0 }
            return total
        }
    }
}

/// Finds breaks in captured audio from the times its buffers were recorded.
///
/// A break means the microphone was not being read, for example because the
/// system suspended the app.
nonisolated struct CaptureGapDetector {
    /// Buffers that arrive this close to on time are treated as continuous.
    static let tolerance: TimeInterval = 0.25

    private var expectedStart: TimeInterval?

    /// How much audio went unrecorded before a buffer that starts at `start` and lasts `duration`.
    mutating func gap(beforeBufferAt start: TimeInterval, lasting duration: TimeInterval) -> TimeInterval {
        defer { expectedStart = start + duration }
        guard let expectedStart else { return 0 }
        let gap = start - expectedStart
        return gap > Self.tolerance ? gap : 0
    }
}

extension AsyncStream.Continuation where Element: Sendable {
    /// Yields `value` and returns the element the stream discarded to make room for it, if any.
    nonisolated func yieldReturningDropped(_ value: Element) -> Element? {
        if case .dropped(let dropped) = yield(value) { dropped } else { nil }
    }
}
