import Foundation
import Testing
@testable import GotIt

struct MissedAudioTests {
    @Test func buffersThatFollowOnHaveNoGap() {
        var detector = CaptureGapDetector()
        #expect(detector.gap(beforeBufferAt: 100, lasting: 0.1) == 0)
        #expect(detector.gap(beforeBufferAt: 100.1, lasting: 0.1) == 0)
        // Slightly late is jitter, not lost audio.
        #expect(detector.gap(beforeBufferAt: 100.3, lasting: 0.1) == 0)
    }

    @Test func aBreakInCaptureIsMeasuredFromWhereThePreviousBufferEnded() {
        var detector = CaptureGapDetector()
        _ = detector.gap(beforeBufferAt: 100, lasting: 0.1)

        let gap = detector.gap(beforeBufferAt: 130.1, lasting: 0.1)
        #expect(abs(gap - 30) < 0.001)
        #expect(detector.gap(beforeBufferAt: 130.2, lasting: 0.1) == 0, "the gap is reported once")
    }

    @Test func tallyHandsOverItsTotalOnce() {
        let tally = MissedAudioTally()
        tally.add(1.5)
        tally.add(0.5)
        tally.add(-3)

        #expect(tally.take() == 2)
        #expect(tally.take() == 0)
    }

    @Test func aFullQueueGivesBackTheOldestElement() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(2))

        #expect(continuation.yieldReturningDropped(1) == nil)
        #expect(continuation.yieldReturningDropped(2) == nil)
        #expect(continuation.yieldReturningDropped(3) == 1)
        continuation.finish()

        var kept: [Int] = []
        for await value in stream { kept.append(value) }
        #expect(kept == [2, 3])
    }
}
