import Testing
@testable import GotIt

struct CumulativeTranscriptSplitterTests {
    @Test func holdsBackTheWordStillBeingSpoken() {
        var splitter = CumulativeTranscriptSplitter()

        #expect(splitter.update("Hello") == .init(volatile: "Hello"))
        #expect(splitter.update("Hello wor") == .init(finalized: "Hello ", volatile: "wor"))
        #expect(splitter.update("Hello world.") == .init(volatile: "world."))
        #expect(splitter.update("Hello world. Next") == .init(finalized: "world. ", volatile: "Next"))
    }

    @Test func reportsNothingWhenTheTranscriptHasNotChanged() {
        var splitter = CumulativeTranscriptSplitter()

        #expect(splitter.update("") == nil)
        #expect(splitter.update("One two") != nil)
        #expect(splitter.update("One two") == nil)
    }

    @Test func finishingSettlesTheLastWord() {
        var splitter = CumulativeTranscriptSplitter()
        _ = splitter.update("One two")

        #expect(splitter.finish("One two three") == .init(finalized: "two three"))
        #expect(splitter.finish("One two three") == .init())
    }

    @Test func piecesAddUpToTheWholeTranscript() {
        let whole = "The café's naïve owner said: “déjà vu” — twice."
        var splitter = CumulativeTranscriptSplitter()
        var transcript = Transcript()
        var end = whole.startIndex
        while end < whole.endIndex {
            end = whole.index(end, offsetBy: 3, limitedBy: whole.endIndex) ?? whole.endIndex
            if let update = splitter.update(String(whole[..<end])) { transcript.apply(update) }
        }
        transcript.apply(splitter.finish(whole))

        #expect(transcript.plainText == whole)
    }
}
