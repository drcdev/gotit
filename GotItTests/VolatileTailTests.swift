import CoreMedia
import Testing
@testable import GotIt

struct VolatileTailTests {
    private func range(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 1000),
            end: CMTime(seconds: end, preferredTimescale: 1000)
        )
    }

    @Test func aLongerGuessForTheSameAudioReplacesTheShorterOne() {
        var tail = VolatileTail()
        tail.revise(range(0, 1), with: "I scream")
        tail.revise(range(0, 2), with: "Ice cream is")

        #expect(tail.text == "Ice cream is")
    }

    @Test func guessesForDifferentAudioSitSideBySideInTimeOrder() {
        var tail = VolatileTail()
        tail.revise(range(2, 4), with: "second")
        tail.revise(range(0, 2), with: "first")
        tail.revise(range(2, 4), with: "second, revised")

        #expect(tail.text == "first second, revised")
    }

    @Test func aFinalResultClearsOnlyTheAudioItCovers() {
        var tail = VolatileTail()
        tail.revise(range(0, 2), with: "first")
        tail.revise(range(2, 4), with: "second")
        tail.finalize(range(0, 2))

        #expect(tail.text == "second")

        tail.finalize(range(2, 4))
        #expect(tail.text.isEmpty)
    }
}
